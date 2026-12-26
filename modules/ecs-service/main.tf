locals {
  discovery_service_arn = var.existing_discovery_service_arn != null ? var.existing_discovery_service_arn : aws_service_discovery_service.service[0].arn
}

locals {
  execution_secret_arns = var.cloudflared == null ? var.execution_secret_arns : setunion(
    var.execution_secret_arns, toset([var.cloudflared.token_secret_arn])
  )

  # Roles are created here unless the caller supplies existing ones (bootstrap-managed, for example Finance). The
  # inline policies below always attach to the role in use.
  create_execution_role = var.existing_execution_role_arn == null
  create_task_role      = var.existing_task_role_arn == null
  execution_role_arn    = local.create_execution_role ? aws_iam_role.execution[0].arn : var.existing_execution_role_arn
  task_role_arn         = local.create_task_role ? aws_iam_role.app[0].arn : var.existing_task_role_arn
  execution_role_name   = regex("[^/]+$", local.execution_role_arn)
  task_role_name        = regex("[^/]+$", local.task_role_arn)
}

# RPL-649 secret boundary. Enforced only when secret_scope is set; null keeps the current plan.
locals {
  scope_on         = var.secret_scope != null
  scope_prefix     = local.scope_on ? "${var.secret_scope.environment}/${var.secret_scope.service}/" : ""
  scope_exceptions = local.scope_on ? keys(var.secret_scope.shared_exceptions) : []

  # Declared = what containers name, plus the Tunnel token of the sidecar. Base ARN drops an ECS JSON-key suffix
  # (name:key:: has 9 colon parts, the base has 7). SSM parameter ARNs have 6 parts and stay unchanged.
  # Secrets named inside additional_containers (for example the carelog TLS bundle or a sidecar) are declared too.
  additional_secret_refs = flatten([for c in var.additional_containers : [for s in try(c.secrets, []) : s.valueFrom]])
  declared_secret_refs   = concat(values(var.secrets), var.cloudflared == null ? [] : [var.cloudflared.token_secret_arn], local.additional_secret_refs)
  declared_bases         = [for r in local.declared_secret_refs : try(join(":", slice(split(":", r), 0, 7)), r)]
  iam_bases              = [for r in local.execution_secret_arns : try(join(":", slice(split(":", r), 0, 7)), r)]

  # Per declared base: exact exception, or in scope. Parts: arn:partition:service:region:account:resource...
  # The path check is an exact-prefix match with a trailing slash ("dev/carelog/" is not "dev/carelog-x/"), plus
  # a 6-character Secrets Manager suffix, no double slash, and no "." or ".." segment.
  declared_in_scope = [for b in local.declared_bases : local.scope_on ? (
    contains(local.scope_exceptions, b) ? true : (
      try(split(":", b)[1], "") == "aws" &&
      try(split(":", b)[3], "") == var.secret_scope.region &&
      try(split(":", b)[4], "") == var.secret_scope.account_id &&
      (
        (try(split(":", b)[2], "") == "secretsmanager" && length(split(":", b)) == 7 && can(regex("^${local.scope_prefix}[A-Za-z0-9_+=./@-]+-[A-Za-z0-9]{6}$", try(split(":", b)[6], "")))) ||
        (try(split(":", b)[2], "") == "ssm" && can(regex("^parameter/${local.scope_prefix}[A-Za-z0-9_./-]+$", try(join(":", slice(split(":", b), 5, length(split(":", b)))), ""))))
      ) &&
      !strcontains(b, "//") && !can(regex("/\\.\\.?(/|$)", b))
    )
  ) : true]

  scope_all_ok = alltrue(local.declared_in_scope)
  # Declared set and execution-role grant set must be identical (sidecar token included on both sides).
  scope_sets_equal = length(setsubtract(toset(local.declared_bases), toset(local.iam_bases))) == 0 && length(setsubtract(toset(local.iam_bases), toset(local.declared_bases))) == 0
  # The grant must name the base secret, not a JSON-key form.
  iam_names_base = alltrue([for r in local.execution_secret_arns : r == try(join(":", slice(split(":", r), 0, 7)), r)])
}

# Address moves for roots that created these roles before the count was introduced (state moves, not replacements).
moved {
  from = aws_iam_role.execution
  to   = aws_iam_role.execution[0]
}

moved {
  from = aws_iam_role.app
  to   = aws_iam_role.app[0]
}

data "aws_caller_identity" "current" {}

# Task role trust. Default: ECS service principal only (unchanged). assume_role_source_conditions adds the
# confused-deputy guards that the live DEV roles already carry.
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    dynamic "condition" {
      for_each = var.assume_role_source_conditions ? [1] : []
      content {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }
    }
    dynamic "condition" {
      for_each = var.assume_role_source_conditions ? [1] : []
      content {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:*"]
      }
    }
  }
}
resource "aws_cloudwatch_log_group" "service" {
  name              = "/ecs/${var.name}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}
resource "aws_iam_role" "execution" {
  count                = local.create_execution_role ? 1 : 0
  name                 = "${var.name}-execution"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.execution_permissions_boundary_arn
  tags                 = var.tags
}
resource "aws_iam_role" "app" {
  count                = local.create_task_role ? 1 : 0
  name                 = "${var.name}-task"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.task_permissions_boundary_arn
  tags                 = var.tags
}
data "aws_iam_policy_document" "execution" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = distinct(concat([var.ecr_repository_arn], var.cloudflared == null ? [] : [var.cloudflared.ecr_repository_arn], tolist(var.additional_ecr_repository_arns))) # distinct: a repo shared by app and sidecar is listed once
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.service.arn}:*"]
  }
  dynamic "statement" {
    for_each = length(local.execution_secret_arns) > 0 ? [1] : []
    content {
      actions   = ["secretsmanager:GetSecretValue", "ssm:GetParameters"]
      resources = tolist(local.execution_secret_arns)
    }
  }
  dynamic "statement" {
    for_each = length(var.execution_kms_key_arns) > 0 ? [1] : []
    content {
      actions   = ["kms:Decrypt"]
      resources = tolist(var.execution_kms_key_arns)
    }
  }
}
resource "aws_iam_role_policy" "execution" {
  role   = local.execution_role_name
  policy = data.aws_iam_policy_document.execution.json
}
resource "aws_iam_role_policy" "app" {
  count  = var.app_policy_json == null ? 0 : 1
  role   = local.task_role_name
  policy = var.app_policy_json
}
resource "aws_security_group" "service" {
  name        = var.name
  description = "Private tasks for ${var.name}"
  vpc_id      = var.vpc_id
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = var.tags
}
moved {
  from = aws_service_discovery_service.service
  to   = aws_service_discovery_service.service[0]
}

resource "aws_service_discovery_service" "service" {
  count = var.existing_discovery_service_arn == null ? 1 : 0
  name  = var.name
  dns_config {
    namespace_id = var.namespace_id
    dns_records {
      ttl  = 10
      type = "A"
    }
    routing_policy = "MULTIVALUE"
  }
  dynamic "health_check_custom_config" {
    for_each = var.service_discovery_custom_health_check ? [1] : []
    content {}
  }
  tags = var.tags
}
resource "aws_ecs_task_definition" "baseline" {
  family                   = var.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.cpu)
  memory                   = tostring(var.memory)
  execution_role_arn       = local.execution_role_arn
  task_role_arn            = local.task_role_arn
  skip_destroy             = true
  dynamic "volume" {
    for_each = var.volume_names
    content {
      name = volume.value
    }
  }
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = !local.scope_on || local.scope_all_ok
      error_message = "A declared secret is outside secret_scope (other service or environment, account, region or partition, name rule, or not in shared_exceptions). Values are not shown."
    }
    precondition {
      condition     = !local.scope_on || local.scope_sets_equal
      error_message = "Execution role secret grants must equal the declared secrets (base ARNs, Tunnel token included). Extra or missing ARNs are rejected."
    }
    precondition {
      condition     = !local.scope_on || local.iam_names_base
      error_message = "Execution role grants must name the base secret ARN, without a JSON key suffix."
    }
  }
  container_definitions = jsonencode(concat([merge({
    name             = var.name
    image            = var.image
    essential        = true
    stopTimeout      = 120
    portMappings     = [{ containerPort = var.container_port, protocol = "tcp" }]
    environment      = [for key in sort(keys(var.environment)) : { name = key, value = var.environment[key] }]
    secrets          = [for key in sort(keys(var.secrets)) : { name = key, valueFrom = var.secrets[key] }]
    healthCheck      = { command = var.health_check.command, interval = var.health_check.interval, timeout = var.health_check.timeout, retries = var.health_check.retries, startPeriod = var.health_check.start_period }
    logConfiguration = { logDriver = "awslogs", options = { awslogs-group = aws_cloudwatch_log_group.service.name, awslogs-region = var.region, awslogs-stream-prefix = "app" } }
    }, length(var.app_mount_points) == 0 ? {} : {
    mountPoints = [for m in var.app_mount_points : { sourceVolume = m.source_volume, containerPath = m.container_path, readOnly = m.read_only }]
    }, length(var.app_depends_on) == 0 ? {} : {
    dependsOn = [for d in var.app_depends_on : { containerName = d.container_name, condition = d.condition }]
    })], var.cloudflared == null ? [] : [{
    name      = "cloudflared"
    image     = var.cloudflared.image
    essential = true
    command   = ["tunnel", "--no-autoupdate", "run"]
    dependsOn = [{ containerName = var.name, condition = "HEALTHY" }]
    secrets   = [{ name = "TUNNEL_TOKEN", valueFrom = var.cloudflared.token_secret_arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.service.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "tunnel"
      }
    }
  }], var.additional_containers))
  # Release workflow selects the newest ACTIVE revision with td-source=terraform-baseline as its base.
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline" })
}
resource "aws_ecs_service" "service" {
  name                               = var.name
  cluster                            = var.cluster_arn
  task_definition                    = coalesce(var.first_task_definition_arn, aws_ecs_task_definition.baseline.arn)
  desired_count                      = var.desired_count
  launch_type                        = "FARGATE"
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = var.health_check_grace_period_seconds
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.service.id]
    assign_public_ip = var.assign_public_ip
  }
  service_registries { registry_arn = local.discovery_service_arn }
  dynamic "load_balancer" {
    for_each = var.target_group_arn == null ? [] : [var.target_group_arn]
    content {
      target_group_arn = load_balancer.value
      container_name   = var.name
      container_port   = var.container_port
    }
  }
  depends_on = [aws_iam_role_policy.execution, aws_iam_role_policy.app]
  lifecycle { ignore_changes = [task_definition, desired_count] }
  tags = var.tags
}
