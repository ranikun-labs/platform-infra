# oh-my-ai remote-harness Lambda pilot GitHub OIDC deploy role (RPL-400, DEC-085 single source).
# Ownership move only: the role was created by CloudFormation (oh-my-ai server/deploy/github-oidc-deploy-role.yaml,
# stack oh-my-ai-remote-harness-github-deploy). This file reproduces the LIVE role as is and imports it (imports.tf).
# No new permission is added here (the OAuth statements of OAUTH-LAMBDA.md section 4 are a separate change after import).
#
#   * Name: kept as is (CloudFormation-generated suffix). Never renamed, so the ARN in the oh-my-ai environment variable
#     AWS_DEPLOY_ROLE_ARN stays valid.
#   * Trust: reused GitHub OIDC provider, aud sts.amazonaws.com, ONE exact sub (immutable IDs) = environment lambda-pilot of
#     ranikun-labs/oh-my-ai. No wildcard, no ref condition.
#   * Permissions: one inline policy, remote-harness-lambda-pilot-deploy. No managed policy, no boundary, no tags (live has none).
#     No IAM write, no destroy and delete-url actions (destructive work stays Owner local).
#   * Applied by an administrator locally, like every resource in this root. CI never applies this root (README).
#   * The exec role (<function>-<region>-exec), the OIDC provider and the Lambda are NOT managed here.

locals {
  omai_sub      = "repo:${local.owner}@${var.github_repository_owner_id}/oh-my-ai@${var.omai_github_repository_id}:environment:lambda-pilot"
  omai_fn_arn   = "arn:aws:lambda:${var.aws_region}:${local.acct}:function:${var.omai_function_name}"
  omai_exec_arn = "arn:aws:iam::${local.acct}:role/${var.omai_function_name}-${var.aws_region}-exec"
  omai_log_arn  = "arn:aws:logs:${var.aws_region}:${local.acct}:log-group"
  omai_budget   = "arn:aws:budgets::${local.acct}:budget/${var.omai_function_name}-${var.aws_region}"
}

data "aws_iam_policy_document" "omai_deploy_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = [local.trust_audience]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.omai_sub]
    }
  }
}

resource "aws_iam_role" "omai_deploy" {
  name                 = var.omai_deploy_role_name
  description          = "GitHub Actions deploy role for remote-harness Lambda pilot (environment lambda-pilot only)"
  assume_role_policy   = data.aws_iam_policy_document.omai_deploy_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "omai_deploy" {
  # lambda-pilot.sh deploy/status/stop/resume Lambda APIs, one function only. Left out on purpose: DeleteFunction,
  # DeleteFunctionUrlConfig, RemovePermission (destroy and delete-url are Owner local only).
  statement {
    sid = "LambdaPilotFunction"
    actions = [
      "lambda:CreateFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:UpdateFunctionCode",
      "lambda:UpdateFunctionConfiguration",
      "lambda:PutFunctionConcurrency",
      "lambda:GetFunctionConcurrency",
      "lambda:CreateFunctionUrlConfig",
      "lambda:GetFunctionUrlConfig",
      "lambda:AddPermission",
      "lambda:ListTags",
      "lambda:TagResource",
    ]
    resources = [local.omai_fn_arn]
  }
  # Exec role is read only (owner tag check). No IAM write.
  statement {
    sid       = "ExecRoleRead"
    actions   = ["iam:GetRole", "iam:ListRoleTags"]
    resources = [local.omai_exec_arn]
  }
  statement {
    sid       = "PassExecRoleToLambdaOnly"
    actions   = ["iam:PassRole"]
    resources = [local.omai_exec_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
  }
  statement {
    sid = "LogGroupManage"
    actions = [
      "logs:CreateLogGroup",
      "logs:PutRetentionPolicy",
      "logs:TagResource",
      "logs:ListTagsForResource",
    ]
    resources = [
      "${local.omai_log_arn}:/aws/lambda/${var.omai_function_name}",
      "${local.omai_log_arn}:/aws/lambda/${var.omai_function_name}:*",
    ]
  }
  # Copied as is from the live role (the second ARN shape is marked UNKNOWN in the CloudFormation template too).
  statement {
    sid       = "LogGroupDescribe"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["${local.omai_log_arn}:*", "${local.omai_log_arn}::log-stream:"]
  }
  statement {
    sid       = "BudgetsRead"
    actions   = ["budgets:ViewBudget"]
    resources = ["${local.omai_budget}-budget-low", "${local.omai_budget}-budget-high"]
  }
  # sts:GetCallerIdentity has no resource-level permission.
  statement {
    sid       = "WhoAmI"
    actions   = ["sts:GetCallerIdentity"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "omai_deploy" {
  name   = "remote-harness-lambda-pilot-deploy"
  role   = aws_iam_role.omai_deploy.id
  policy = data.aws_iam_policy_document.omai_deploy.json
}
