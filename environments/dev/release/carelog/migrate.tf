# DEV DB migration one-off task (RPL-387). Flyway runs as an ECS one-off task inside the VPC.
# The image is per-commit (built by carelog-be and registered as a new revision by the workflow); this baseline
# pins only the Flyway runtime. Boundary files are NOT changed here: the deployer boundary version is owned by RPL-174.

locals {
  migrate_family   = "dev-carelog-migrate"
  migrate_task_arn = "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:task-definition/${local.migrate_family}:*"
  cluster_arn      = "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:cluster/${var.cluster_name}"
  task_arn_prefix  = "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:task/${var.cluster_name}/*"
  db_cluster_arn   = "arn:aws:rds:${var.aws_region}:${var.aws_account_id}:cluster:${var.migrate.db_cluster_identifier}"
  db_snapshot_arn  = "arn:aws:rds:${var.aws_region}:${var.aws_account_id}:cluster-snapshot:*"
  ecr_arn          = module.release["carelog"].ecr_repository_arn
}

resource "aws_cloudwatch_log_group" "migrate" {
  name              = "/ecs/${local.migrate_family}"
  retention_in_days = var.migrate.log_retention_days
  tags              = var.tags
}

data "aws_iam_policy_document" "migrate_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "migrate_execution" {
  name                 = "${local.migrate_family}-execution"
  assume_role_policy   = data.aws_iam_policy_document.migrate_assume.json
  permissions_boundary = var.migrate.execution_permissions_boundary_arn
  tags                 = var.tags
}

# Execution role only: image pull, its own log stream, and the one dedicated migrate DB secret (no shared admin credential). No task role (Flyway calls no AWS API).
data "aws_iam_policy_document" "migrate_execution" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [local.ecr_arn]
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.migrate.arn}:*"]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.migrate.db_secret_arn]
  }
}

resource "aws_iam_role_policy" "migrate_execution" {
  role   = aws_iam_role.migrate_execution.id
  policy = data.aws_iam_policy_document.migrate_execution.json
}

resource "aws_ecs_task_definition" "migrate" {
  family                   = local.migrate_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.migrate_execution.arn
  skip_destroy             = true
  container_definitions = jsonencode([{
    name      = "flyway"
    image     = var.migrate.image_baseline
    essential = true
    environment = [
      { name = "FLYWAY_URL", value = var.migrate.jdbc_url },
      { name = "FLYWAY_SCHEMAS", value = var.migrate.schema },
      { name = "FLYWAY_CREATE_SCHEMAS", value = "false" },
      { name = "FLYWAY_BASELINE_ON_MIGRATE", value = "false" },
      { name = "FLYWAY_LOCATIONS", value = "filesystem:/flyway/sql" },
      { name = "FLYWAY_CLEAN_DISABLED", value = "true" },
      { name = "FLYWAY_OUT_OF_ORDER", value = "false" },
      { name = "FLYWAY_VALIDATE_ON_MIGRATE", value = "true" },
      # Aurora Serverless v2 resumes from 0 ACU in about 15s. Flyway CLI retries the first connection for about 50s
      # (10 retries x 5s). Retry settings only; baseline, validation and clean rules are unchanged (see the test).
      { name = "FLYWAY_CONNECT_RETRIES", value = "10" },
      { name = "FLYWAY_CONNECT_RETRIES_INTERVAL", value = "5" },
    ]
    secrets = [
      { name = "FLYWAY_USER", valueFrom = "${var.migrate.db_secret_arn}:username::" },
      { name = "FLYWAY_PASSWORD", valueFrom = "${var.migrate.db_secret_arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.migrate.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "flyway"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline" })
}

# Deploy role additions, scoped to the migrate family, this cluster, and this DB cluster.
data "aws_iam_policy_document" "deployer_migrate" {
  statement {
    actions   = ["ecs:RunTask"]
    resources = [local.migrate_task_arn, local.cluster_arn]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
  }
  # Per-commit revisions are registered by the workflow. The existing grant in modules/dev-release covers only the
  # ranikun-carelog-dev-api family, so this statement is needed for the migrate family (not redundant).
  statement {
    actions   = ["ecs:RegisterTaskDefinition"]
    resources = [local.migrate_task_arn]
  }
  statement {
    actions   = ["ecs:DescribeTasks"]
    resources = [local.task_arn_prefix]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
  }
  # Owner decision C2 (PR body): PassRole lets the deployer attach this execution role to a task definition; the
  # execution role may read only the dedicated migrate DB secret.
  statement {
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.migrate_execution.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    actions   = ["rds:CreateDBClusterSnapshot"]
    resources = [local.db_cluster_arn, local.db_snapshot_arn]
  }
  # UNKNOWN: resource-level support of DescribeDBClusterSnapshots is not verified here (see PR Owner checks).
  statement {
    actions   = ["rds:DescribeDBClusterSnapshots"]
    resources = [local.db_snapshot_arn]
  }
}

resource "aws_iam_role_policy" "deployer_migrate" {
  role   = module.release["carelog"].deployer_role_name
  policy = data.aws_iam_policy_document.deployer_migrate.json
}
