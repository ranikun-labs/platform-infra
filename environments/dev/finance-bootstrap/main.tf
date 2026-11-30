# CANDIDATE. Nothing is created while var.enabled is false. Administrator bootstrap only (see runbook).
#
# Design:
#   - Boundaries live here, not in the Finance root, so the infra apply role cannot rewrite them.
#   - The apply role's grant set and its permission boundary are the SAME document (boundary = upper bound). The document
#     contains explicit Deny statements for boundary tampering, boundary removal and changes to the apply role itself.
#   - Role writes are limited to the two exact Finance role ARNs and to the exact boundary for each role.
#   - Security groups and Cloud Map services are scoped by the Owner resource tag (service_owner_tag).
#   - Every name below is a live-pattern name: policy/dev-boundary/<role-name> with the live path /dev-boundary/.
#
# Live facts this follows (read-only, see runbook): live core and carelog boundaries use the same path and naming;
# live task boundary is Deny * (no task permissions); live execution boundary uses exact secret ARNs; live deploy
# role limits ecs:RegisterTaskDefinition to task-definition/<family>:* and UpdateService to ecs:task-definition.

locals {
  on          = var.enabled ? 1 : 0
  svc         = "ranikun-finance-dev-api"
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

# ---- Infra apply role: grant set (identity policy) + explicit Deny statements. The boundary document is the same.
data "aws_iam_policy_document" "apply" {
  statement {
    sid       = "ReadOnlyRefresh"
    actions   = ["sts:GetCallerIdentity", "ecs:DescribeServices", "ecs:DescribeClusters", "ecs:DescribeTaskDefinition", "logs:DescribeLogGroups", "ec2:Describe*", "servicediscovery:GetOperation", "servicediscovery:GetService", "servicediscovery:ListServices", "servicediscovery:ListTagsForResource", "servicediscovery:GetNamespace"]
    resources = ["*"]
  }
  # ECS service of this root only. UpdateService may only point at revisions of this family (live deploy pattern).
  statement {
    sid       = "EcsServiceLifecycle"
    actions   = ["ecs:CreateService", "ecs:DeleteService", "ecs:TagResource", "ecs:UntagResource", "ecs:ListTagsForResource"]
    resources = [local.service_arn]
  }
  statement {
    sid       = "EcsUpdateServiceRevisionsOfFamilyOnly"
    actions   = ["ecs:UpdateService"]
    resources = [local.service_arn]
    condition {
      test     = "ArnLike"
      variable = "ecs:task-definition"
      values   = [local.td_arn]
    }
  }
  statement {
    sid       = "TaskDefinitionsOfFamilyOnly"
    actions   = ["ecs:RegisterTaskDefinition", "ecs:DeregisterTaskDefinition", "ecs:TagResource"]
    resources = [local.td_arn]
  }
  # Cloud Map: create in this namespace; update/delete only services carrying the Finance Owner tag.
  statement {
    sid       = "CloudMapCreateInNamespace"
    actions   = ["servicediscovery:CreateService"]
    resources = [local.ns_arn]
  }
  statement {
    sid       = "CloudMapOwnedServicesOnly"
    actions   = ["servicediscovery:UpdateService", "servicediscovery:DeleteService", "servicediscovery:TagResource", "servicediscovery:UntagResource"]
    resources = ["arn:aws:servicediscovery:${var.region}:${local.acct}:service/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Owner"
      values   = [var.service_owner_tag]
    }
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
      values   = [var.service_owner_tag]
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
      values   = [var.service_owner_tag]
    }
  }
  statement {
    sid       = "SecurityGroupChangeOwnedOnly"
    actions   = ["ec2:DeleteSecurityGroup", "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress", "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress", "ec2:CreateTags", "ec2:DeleteTags"]
    resources = ["arn:aws:ec2:${var.region}:${local.acct}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Owner"
      values   = [var.service_owner_tag]
    }
  }
  # Finance roles: exact ARNs only. Creation and boundary changes require the exact boundary for that role.
  statement {
    sid       = "FinanceRolesReadOnly"
    actions   = ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole"]
    resources = [local.exec_role_arn, local.task_role_arn]
  }
  statement {
    sid       = "CreateExecutionRoleWithExecutionBoundaryOnly"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = [local.exec_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.exec_boundary]
    }
  }
  statement {
    sid       = "CreateTaskRoleWithTaskBoundaryOnly"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = [local.task_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.task_boundary]
    }
  }
  statement {
    sid       = "FinanceRolesManage"
    actions   = ["iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy"]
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
  # Read-only refresh of the two boundaries (no write action on them is granted anywhere).
  statement {
    sid       = "BoundariesReadOnly"
    actions   = ["iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions"]
    resources = [local.exec_boundary, local.task_boundary, local.apply_boundary]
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
      values   = ["dev/finance", "dev/finance/*"]
    }
  }
  # ---- Explicit denies: boundary tampering, boundary removal, and changes to the apply role itself.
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

# Boundary of the apply role = the same document (the explicit Deny statements constrain the boundary as well).
resource "aws_iam_policy" "boundary_execution" {
  count       = local.on
  name        = "${local.svc}-execution"
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance execution role."
  policy      = data.aws_iam_policy_document.boundary_execution.json
  tags        = { Owner = var.service_owner_tag, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_policy" "boundary_task" {
  count       = local.on
  name        = "${local.svc}-task"
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance task role. Deny all, like live."
  policy      = data.aws_iam_policy_document.boundary_task.json
  tags        = { Owner = var.service_owner_tag, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_policy" "boundary_apply" {
  count       = local.on
  name        = local.apply_name
  path        = "/dev-boundary/"
  description = "Permission boundary (candidate) for the Finance infra apply role."
  policy      = data.aws_iam_policy_document.apply.json
  tags        = { Owner = var.service_owner_tag, ManagedBy = "terraform-bootstrap" }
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

resource "aws_iam_role" "apply" {
  count                = local.on
  name                 = local.apply_name
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  permissions_boundary = aws_iam_policy.boundary_apply[0].arn
  tags                 = { Owner = var.service_owner_tag, ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_role_policy" "apply" {
  count  = local.on
  name   = "finance-infra-apply"
  role   = aws_iam_role.apply[0].id
  policy = data.aws_iam_policy_document.apply.json
}
