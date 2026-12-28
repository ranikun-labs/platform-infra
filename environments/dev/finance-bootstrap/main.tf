# CANDIDATE. Nothing is created while var.enabled is false. Administrator bootstrap only (see runbook).
#
# Design:
#   - Boundaries live here, not in the Finance root, so the infra apply role cannot rewrite them.
#   - Two documents for the apply role, sized for their IAM quotas:
#       * managed boundary (aws_iam_policy.boundary_apply, quota 6,144 non-whitespace characters): a coarse upper bound,
#         service-level Allow plus the shared IAM and explicit Deny statements.
#       * inline grant set (aws_iam_role_policy.apply, role inline quota 10,240): the exact permissions.
#     Effective permissions = intersection. The explicit Deny statements constrain both documents.
#   - Role writes are limited to the two exact Finance role ARNs and to the exact boundary for each role.
#   - Security groups and Cloud Map services are scoped by the Owner resource tag (finance-naming owner_tag).
#   - Every name below is a live-pattern name: policy/dev-boundary/<role-name> with the live path /dev-boundary/.
#
# Live facts this follows (read-only, see runbook): live core and carelog boundaries use the same path and naming;
# live task boundary is Deny * (no task permissions); live execution boundary uses exact secret ARNs; live deploy
# role limits ecs:RegisterTaskDefinition to task-definition/<family>:* and UpdateService to ecs:task-definition.

module "naming" {
  source = "../../../modules/finance-naming"
}

locals {
  on          = var.enabled ? 1 : 0
  svc         = module.naming.service_name
  owner       = module.naming.owner_tag
  apply_name  = "ranikun-finance-dev-infra-apply"
  acct        = var.aws_account_id
  cluster_arn = var.shared.cluster_arn
  service_arn = "${replace(local.cluster_arn, ":cluster/", ":service/")}/${local.svc}"
  td_arn      = "arn:aws:ecs:${var.region}:${local.acct}:task-definition/${local.svc}:*"
  log_group   = "arn:aws:logs:${var.region}:${local.acct}:log-group:/ecs/${local.svc}"
  vpc_arn     = "arn:aws:ec2:${var.region}:${local.acct}:vpc/${var.shared.vpc_id}"
  ns_arn      = "arn:aws:servicediscovery:${var.region}:${local.acct}:namespace/${var.shared.namespace_id}"
  state_arn   = "arn:aws:s3:::ranikun-dev-tfstate-${local.acct}"

  boundary_prefix = "arn:aws:iam::${local.acct}:policy/dev-boundary/"
  exec_boundary   = "${local.boundary_prefix}${local.svc}-execution"
  task_boundary   = "${local.boundary_prefix}${local.svc}-task"
  apply_boundary  = "${local.boundary_prefix}${local.apply_name}"

  exec_role_arn  = "arn:aws:iam::${local.acct}:role/${local.svc}-execution"
  task_role_arn  = "arn:aws:iam::${local.acct}:role/${local.svc}-task"
  apply_role_arn = "arn:aws:iam::${local.acct}:role/${local.apply_name}"
}

# ---- Execution role boundary: image pull, its own log stream, exact runtime secrets. Explicit Deny for IAM.
data "aws_iam_policy_document" "boundary_execution" {
  statement {
    sid       = "PullFinanceImage"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [var.finance_ecr_repository_arn]
  }
  statement {
    sid       = "EcrAuthToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "OwnLogStream"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_group}:log-stream:*"]
  }
  dynamic "statement" {
    for_each = length(var.execution_secret_arns) == 0 ? [] : [1]
    content {
      sid       = "RuntimeSecrets"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = tolist(var.execution_secret_arns)
    }
  }
  # RPL-636: SSM parameter reads (ssm:GetParameters on the exact listed ARNs only). Empty list adds no statement.
  dynamic "statement" {
    for_each = length(var.execution_ssm_parameter_arns) == 0 ? [] : [1]
    content {
      sid       = "ReadFinanceSsmParameters"
      actions   = ["ssm:GetParameters"]
      resources = tolist(var.execution_ssm_parameter_arns)
    }
  }
  # Decrypt for the parameter key, only through SSM in this region and only for the listed parameter ARNs (encryption
  # context). key/* because the account's aws/ssm key ARN is not managed here (same as the platform precedent).
  dynamic "statement" {
    for_each = length(var.execution_ssm_parameter_arns) == 0 ? [] : [1]
    content {
      sid       = "DecryptSsmParameterKeyViaSsm"
      actions   = ["kms:Decrypt"]
      resources = ["arn:aws:kms:${var.region}:${local.acct}:key/*"]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["ssm.${var.region}.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "kms:EncryptionContext:PARAMETER_ARN"
        values   = tolist(var.execution_ssm_parameter_arns)
      }
    }
  }
  statement {
    sid       = "DenyIam"
    effect    = "Deny"
    actions   = ["iam:*", "sts:*"]
    resources = ["*"]
  }
}

# ---- Task role boundary: live pattern is Deny *. Finance tasks get no AWS permissions from the task role.
data "aws_iam_policy_document" "boundary_task" {
  statement {
    sid       = "DenyAll"
    effect    = "Deny"
    actions   = ["*"]
    resources = ["*"]
  }
}

# ---- Exact grant set of the apply role (inline policy). Role writes are in apply_iam; denies in apply_denies.
data "aws_iam_policy_document" "apply_grants" {
  statement {
    sid       = "ReadOnlyRefresh"
    actions   = ["sts:GetCallerIdentity", "ecs:DescribeServices", "ecs:DescribeClusters", "ecs:DescribeTaskDefinition", "logs:DescribeLogGroups", "ec2:Describe*", "servicediscovery:GetOperation", "servicediscovery:GetService", "servicediscovery:ListServices", "servicediscovery:ListTagsForResource", "servicediscovery:GetNamespace"]
    resources = ["*"]
  }
  # Service-level lifecycle on the one service of this root. CreateService requires the family revision; UpdateService
  # requires it when the request carries a task definition (ignore_changes on task_definition sends none).
  statement {
    sid       = "EcsServiceLifecycle"
    actions   = ["ecs:DeleteService", "ecs:TagResource", "ecs:UntagResource", "ecs:ListTagsForResource"]
    resources = [local.service_arn]
  }
  statement {
    sid       = "EcsCreateServiceFamilyRevisionOnly"
    actions   = ["ecs:CreateService"]
    resources = [local.service_arn]
    condition {
      test     = "ArnLike"
      variable = "ecs:task-definition"
      values   = [local.td_arn]
    }
  }
  statement {
    sid       = "EcsUpdateServiceFamilyRevisionOnly"
    actions   = ["ecs:UpdateService"]
    resources = [local.service_arn]
    condition {
      test     = "ArnLikeIfExists"
      variable = "ecs:task-definition"
      values   = [local.td_arn]
    }
  }
  statement {
    sid       = "TaskDefinitionsOfFamilyOnly"
    actions   = ["ecs:RegisterTaskDefinition", "ecs:DeregisterTaskDefinition", "ecs:TagResource"]
    resources = [local.td_arn]
  }
  statement {
    sid       = "LogGroupOfService"
    actions   = ["logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:TagResource", "logs:UntagResource", "logs:ListTagsForResource"]
    resources = [local.log_group, "${local.log_group}:*"]
  }
  # Security groups: create only inside the shared VPC with the Owner request tag; change only Owner-tagged groups.
  statement {
    sid       = "SecurityGroupCreateInVpcWithOwnerTag"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = [local.vpc_arn, "arn:aws:ec2:${var.region}:${local.acct}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Owner"
      values   = [local.owner]
    }
  }
  statement {
    sid       = "SecurityGroupTagOnCreate"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.acct}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateSecurityGroup"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Owner"
      values   = [local.owner]
    }
  }
  statement {
    sid       = "SecurityGroupChangeOwnedOnly"
    actions   = ["ec2:DeleteSecurityGroup", "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress", "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress", "ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.acct}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Owner"
      values   = [local.owner]
    }
  }
  statement {
    sid       = "TerraformStateOfThisRootOnly"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_arn}/dev/finance/*"]
  }
  statement {
    sid       = "TerraformStateListPrefixOnly"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/finance/", "dev/finance/*"]
    }
  }
}

# ---- IAM statements (shared by the inline grant set and the managed boundary: the exact role and boundary limits).
data "aws_iam_policy_document" "apply_iam" {
  statement {
    sid       = "FinanceRolesReadOnly"
    actions   = ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole"]
    resources = [local.exec_role_arn, local.task_role_arn]
  }
  # Role lifecycle (create, delete, trust, boundary) is bootstrap-only: see DenyRoleLifecycle below. Role inline
  # policies and managed attachments remain, bounded by the Finance boundaries that bootstrap attached to each role.
  statement {
    sid       = "FinanceRolesManage"
    actions   = ["iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.exec_role_arn, local.task_role_arn]
  }
  statement {
    sid       = "PassFinanceRolesToEcsTasksOnly"
    actions   = ["iam:PassRole"]
    resources = [local.exec_role_arn, local.task_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    sid       = "BoundariesReadOnly"
    actions   = ["iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions"]
    resources = [local.exec_boundary, local.task_boundary]
  }
}

# ---- Explicit denies, shared by both apply-role documents.
data "aws_iam_policy_document" "apply_denies" {
  statement {
    sid       = "DenyBoundaryTampering"
    effect    = "Deny"
    actions   = ["iam:CreatePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:TagPolicy", "iam:UntagPolicy"]
    resources = ["${local.boundary_prefix}*"]
  }
  statement {
    sid       = "DenyBoundaryRemoval"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }
  statement {
    sid       = "DenyRoleLifecycleAndTrust"
    effect    = "Deny"
    actions   = ["iam:CreateRole", "iam:DeleteRole", "iam:UpdateAssumeRolePolicy", "iam:PutRolePermissionsBoundary", "iam:DeleteRolePermissionsBoundary", "iam:TagRole", "iam:UntagRole"]
    resources = ["*"]
  }
  statement {
    sid       = "DenySelfModification"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = [local.apply_role_arn, local.apply_boundary]
  }
  statement {
    sid       = "DenyEscalationThroughManagedPolicies"
    effect    = "Deny"
    actions   = ["iam:AttachRolePolicy"]
    resources = [local.exec_role_arn, local.task_role_arn]
    condition {
      test     = "ArnNotLike"
      variable = "iam:PolicyARN"
      values   = ["arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"]
    }
  }
}

# ---- Coarse managed boundary: service-level Allow, then the shared IAM statements and denies. Kept under 6,144 characters.
data "aws_iam_policy_document" "apply_boundary_coarse" {
  statement {
    sid       = "ReadOnlyBroad"
    actions   = ["sts:GetCallerIdentity", "ecs:Describe*", "ecs:List*", "logs:Describe*", "ec2:Describe*", "servicediscovery:Get*", "servicediscovery:List*"]
    resources = ["*"]
  }
  statement {
    sid       = "EcsOfThisService"
    actions   = ["ecs:*"]
    resources = [local.service_arn, local.td_arn, local.cluster_arn]
  }
  statement {
    sid       = "Ec2SecurityGroupsAndTags"
    actions   = ["ec2:*SecurityGroup*", "ec2:*Tags"]
    resources = ["*"]
  }
  statement {
    sid       = "LogGroupOfService"
    actions   = ["logs:*"]
    resources = [local.log_group, "${local.log_group}:*"]
  }
  statement {
    sid       = "TerraformStateOfThisRoot"
    actions   = ["s3:*"]
    resources = ["${local.state_arn}/dev/finance/*", local.state_arn]
  }
}

# ---- Infra apply role inline grant set = exact grants + IAM + denies. Size checked by the tests (<= 10,240).
data "aws_iam_policy_document" "apply" {
  source_policy_documents = [
    data.aws_iam_policy_document.apply_grants.json,
    data.aws_iam_policy_document.apply_iam.json,
    data.aws_iam_policy_document.apply_denies.json,
  ]
}

# ---- Managed boundary of the apply role: coarse upper bound + the same IAM and deny statements.
data "aws_iam_policy_document" "apply_boundary" {
  source_policy_documents = [
    data.aws_iam_policy_document.apply_boundary_coarse.json,
    data.aws_iam_policy_document.apply_iam.json,
    data.aws_iam_policy_document.apply_denies.json,
  ]
}

resource "aws_iam_policy" "boundary_execution" {
  count       = local.on
  name        = "${local.svc}-execution"
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance execution role."
  policy      = data.aws_iam_policy_document.boundary_execution.json
  tags        = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }

  lifecycle {
    precondition {
      # Listed SSM parameters must be in this stack's region and account (no other account or region).
      condition     = alltrue([for a in var.execution_ssm_parameter_arns : split(":", a)[3] == var.region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every execution SSM parameter must be in this stack's region and account (values not shown)."
    }
  }
}

resource "aws_iam_policy" "boundary_task" {
  count       = local.on
  name        = "${local.svc}-task"
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance task role. Deny all, like live."
  policy      = data.aws_iam_policy_document.boundary_task.json
  tags        = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_policy" "boundary_apply" {
  count       = local.on
  name        = local.apply_name
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance infra apply role. Coarse upper bound."
  policy      = data.aws_iam_policy_document.apply_boundary.json
  tags        = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
}

data "aws_iam_policy_document" "apply_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [var.apply_oidc_subject]
    }
  }
}

# Finance task and execution roles: created and trust-bound only here (administrator). The Finance root attaches inline
# policies to them. Trust mirrors the module contract: ECS tasks, with the confused-deputy source conditions.
data "aws_iam_policy_document" "finance_task_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.acct]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${var.region}:${local.acct}:*"]
    }
  }
}

resource "aws_iam_role" "finance_execution" {
  count                = local.on
  name                 = "${local.svc}-execution"
  assume_role_policy   = data.aws_iam_policy_document.finance_task_trust.json
  permissions_boundary = aws_iam_policy.boundary_execution[0].arn
  tags                 = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_role" "finance_task" {
  count                = local.on
  name                 = "${local.svc}-task"
  assume_role_policy   = data.aws_iam_policy_document.finance_task_trust.json
  permissions_boundary = aws_iam_policy.boundary_task[0].arn
  tags                 = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_role" "apply" {
  count                = local.on
  name                 = local.apply_name
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  permissions_boundary = aws_iam_policy.boundary_apply[0].arn
  tags                 = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_role_policy" "apply" {
  count  = local.on
  name   = "finance-infra-apply"
  role   = aws_iam_role.apply[0].id
  policy = data.aws_iam_policy_document.apply.json
}

# Admin-owned Cloud Map service; Finance's apply role has no discovery write permissions.
resource "aws_service_discovery_service" "finance" {
  count = var.enabled ? 1 : 0
  name  = local.svc
  dns_config {
    namespace_id = var.shared.namespace_id
    dns_records {
      ttl  = 10
      type = "A"
    }
    routing_policy = "MULTIVALUE"
  }
  health_check_custom_config {}
  tags = { Owner = local.owner, ManagedBy = "terraform-bootstrap" }
  lifecycle {
    prevent_destroy = true
    # AWS returns no health_check_custom_config for this service, so the empty block above would force a replacement on every plan.
    ignore_changes = [health_check_custom_config]
  }
}
