# CANDIDATE ONLY, OFF by default (permission_candidates.enabled = false creates nothing).
# Owner approval is required before enabling. Enabling creates IAM policies and a role, which are not applied here.
#
# Contract this follows:
#   - Live core and carelog roles attach permission boundaries at policy/dev-boundary/<role-name> (path /dev-boundary/).
#     Their documents are not in this repository (created outside IaC), so this file reproduces the same path and naming
#     for the Finance roles only. Verify the live pattern before enabling (runbook: Finance permission candidates).
#   - Finance roles are created by the ecs-service module (<service>-execution, <service>-task). Each boundary is an upper
#     bound: effective permissions = intersection of the identity policy and the boundary.
#   - The apply role trusts GitHub OIDC with one exact, immutable environment subject (no wildcard), matching the
#     release-root pattern (PR #7: exact subjects, not constructed from variables).
#   - The apply role carries its own permission boundary, which is the upper bound of everything it can grant.
#     It may only touch the ranikun-finance-dev-api names. It cannot change its own role or boundary.
#
# Known gaps (documented, not hidden): ecs:RegisterTaskDefinition, ecs:DescribeTaskDefinition and servicediscovery actions
# do not support resource-level scoping, so they use resource "*". EC2 security group creation is scoped by ec2:Vpc.

locals {
  finance_service     = "ranikun-finance-dev-api"
  boundary_path       = "/dev-boundary/"
  boundary_arn_prefix = "arn:aws:iam::${var.aws_account_id}:policy${local.boundary_path}"
  service_arn         = "${replace(var.shared.cluster_arn, ":cluster/", ":service/")}/${local.finance_service}"
  log_group_arn       = "arn:aws:logs:${var.region}:${var.aws_account_id}:log-group:/ecs/${local.finance_service}"
  secret_prefix       = "arn:aws:secretsmanager:${var.region}:${var.aws_account_id}:secret:ranikun/dev/finance/*"
  state_bucket        = "arn:aws:s3:::ranikun-dev-tfstate-${var.aws_account_id}"
  vpc_arn             = "arn:aws:ec2:${var.region}:${var.aws_account_id}:vpc/${var.shared.vpc_id}"
  candidate_on        = var.permission_candidates.enabled ? 1 : 0
  # Deterministic boundary ARNs. Built from names, not from count-indexed resources, so the always-evaluated
  # apply document stays valid while the candidate is disabled.
  boundary_execution_arn = "${local.boundary_arn_prefix}${local.finance_service}-execution"
  boundary_task_arn      = "${local.boundary_arn_prefix}${local.finance_service}-task"
  boundary_apply_arn     = "${local.boundary_arn_prefix}ranikun-finance-dev-infra-apply"
}

# Execution role boundary: image pull, its own log group, and finance secrets. Nothing else.
data "aws_iam_policy_document" "boundary_execution" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [var.runtime.ecr_repository_arn]
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_group_arn}:*"]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.secret_prefix]
  }
}

# Task role boundary: app-level access must fit here. app_policy_json cannot grant beyond this.
data "aws_iam_policy_document" "boundary_task" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_group_arn}:*"]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.secret_prefix]
  }
}

# Apply role: the grant set and its boundary share this document (boundary = upper bound = same set).
data "aws_iam_policy_document" "apply" {
  statement {
    sid       = "ReadOnlyRefresh"
    actions   = ["sts:GetCallerIdentity", "ecs:DescribeServices", "ecs:DescribeClusters", "ecs:DescribeTaskDefinition", "logs:DescribeLogGroups", "ec2:Describe*", "servicediscovery:Get*", "servicediscovery:List*"]
    resources = ["*"]
  }
  statement {
    sid       = "EcsServiceOfThisRootOnly"
    actions   = ["ecs:CreateService", "ecs:UpdateService", "ecs:DeleteService", "ecs:TagResource", "ecs:UntagResource", "ecs:ListTagsForResource"]
    resources = [local.service_arn]
  }
  statement {
    sid       = "RegisterTaskDefinitionFamily"
    actions   = ["ecs:RegisterTaskDefinition"]
    resources = ["*"]
  }
  statement {
    sid       = "CloudMapForThisService"
    actions   = ["servicediscovery:CreateService", "servicediscovery:UpdateService", "servicediscovery:DeleteService", "servicediscovery:TagResource", "servicediscovery:UntagResource", "servicediscovery:GetOperation"]
    resources = ["*"]
  }
  statement {
    sid       = "LogGroupOfThisService"
    actions   = ["logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:TagResource", "logs:UntagResource", "logs:ListTagsForResource"]
    resources = [local.log_group_arn]
  }
  statement {
    sid       = "NetworkInVpcOnly"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["*"]
    condition {
      test     = "ArnEquals"
      variable = "ec2:Vpc"
      values   = [local.vpc_arn]
    }
  }
  statement {
    sid       = "SecurityGroupRulesOfThisRoot"
    actions   = ["ec2:DeleteSecurityGroup", "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress", "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress", "ec2:CreateTags"]
    resources = ["*"]
    condition {
      test     = "ArnEquals"
      variable = "ec2:Vpc"
      values   = [local.vpc_arn]
    }
  }
  statement {
    sid       = "FinanceRolesReadOnly"
    actions   = ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies"]
    resources = ["arn:aws:iam::${var.aws_account_id}:role/${local.finance_service}-*"]
  }
  statement {
    sid       = "FinanceRolesWithBoundaryOnly"
    actions   = ["iam:CreateRole", "iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:PutRolePermissionsBoundary", "iam:DeleteRolePermissionsBoundary", "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${var.aws_account_id}:role/${local.finance_service}-*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.boundary_execution_arn, local.boundary_task_arn]
    }
  }
  statement {
    sid       = "PassOnlyFinanceRoles"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${var.aws_account_id}:role/${local.finance_service}-*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    sid       = "BoundaryPoliciesOfFinanceOnly"
    actions   = ["iam:CreatePolicy", "iam:DeletePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicyVersion", "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions", "iam:TagPolicy", "iam:UntagPolicy"]
    resources = ["${local.boundary_arn_prefix}${local.finance_service}-*"]
  }
  statement {
    sid       = "TerraformStateOfThisRootOnly"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket}/dev/finance/*"]
  }
  statement {
    sid       = "TerraformStateListPrefix"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/finance/*"]
    }
  }
}

resource "aws_iam_policy" "boundary_execution" {
  count       = local.candidate_on
  name        = "${local.finance_service}-execution"
  path        = local.boundary_path
  description = "Permission boundary (candidate) for the Finance execution role."
  policy      = data.aws_iam_policy_document.boundary_execution.json
  tags        = var.tags
}

resource "aws_iam_policy" "boundary_task" {
  count       = local.candidate_on
  name        = "${local.finance_service}-task"
  path        = local.boundary_path
  description = "Permission boundary (candidate) for the Finance task role."
  policy      = data.aws_iam_policy_document.boundary_task.json
  tags        = var.tags
}

resource "aws_iam_policy" "boundary_apply" {
  count       = local.candidate_on
  name        = "ranikun-finance-dev-infra-apply"
  path        = local.boundary_path
  description = "Permission boundary (candidate) for the Finance infra apply role."
  policy      = data.aws_iam_policy_document.apply.json
  tags        = var.tags
}

data "aws_iam_policy_document" "apply_trust" {
  count = local.candidate_on
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.permission_candidates.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [var.permission_candidates.apply_oidc_subject]
    }
  }
}

resource "aws_iam_role" "apply" {
  count                = local.candidate_on
  name                 = "ranikun-finance-dev-infra-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust[0].json
  permissions_boundary = aws_iam_policy.boundary_apply[0].arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "apply" {
  count  = local.candidate_on
  name   = "finance-infra-apply"
  role   = aws_iam_role.apply[0].id
  policy = data.aws_iam_policy_document.apply.json
}

output "permission_candidate_boundary_arns" {
  description = "Boundary ARNs to set in preserve.*_permissions_boundary_arn once created. Null while disabled."
  value = var.permission_candidates.enabled ? {
    execution = aws_iam_policy.boundary_execution[0].arn
    task      = aws_iam_policy.boundary_task[0].arn
    apply     = aws_iam_policy.boundary_apply[0].arn
  } : null
}

output "permission_candidate_apply_role_arn" {
  value = var.permission_candidates.enabled ? aws_iam_role.apply[0].arn : null
}
