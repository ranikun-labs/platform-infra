# oh-my-ai-fe main deploy read role (RPL-393, related RPL-647, RPL-636). Off by default (count = 0): nothing is created.
# The role lets the main deploy job read ONE SecureString: the Cloudflare deploy token. The token value is never in Terraform
# or state. The Owner writes it out-of-band (environments/dev/github-terraform-apply/README.md, "oh-my-ai-fe Cloudflare deploy token").
#
#   * Trust: reused GitHub OIDC provider, aud sts.amazonaws.com, ONE exact sub = environment devai-web of ranikun-labs/oh-my-ai-fe
#     (immutable IDs). No wildcard, no ref or job_workflow_ref condition. Same shape as omai-deploy-role.tf.
#   * Permissions: ssm:GetParameter on the one parameter, and kms:Decrypt only through SSM for that parameter's ARN
#     (ecs-wake pattern). No other action. No IAM write, no boundary (same as the omai deploy role in this root).
#   * Applied by an administrator locally. CI never applies this root (README).

locals {
  devai_web_enabled   = var.devai_web_deploy_enabled ? 1 : 0
  devai_web_param_arn = "arn:aws:ssm:${var.aws_region}:${local.acct}:parameter/ranikun/dev/devai-web/cloudflare-deploy-token"
  devai_web_sub       = var.devai_web_github_repository_id == null ? "" : "repo:${local.owner}@${var.github_repository_owner_id}/oh-my-ai-fe@${var.devai_web_github_repository_id}:environment:devai-web"
}

data "aws_iam_policy_document" "devai_web_deploy_trust" {
  count = local.devai_web_enabled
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
      values   = [local.devai_web_sub]
    }
  }
}

resource "aws_iam_role" "devai_web_deploy" {
  count                = local.devai_web_enabled
  name                 = var.devai_web_deploy_role_name
  description          = "GitHub Actions main deploy read role for oh-my-ai-fe (environment devai-web only). Reads the Cloudflare deploy token parameter only."
  assume_role_policy   = data.aws_iam_policy_document.devai_web_deploy_trust[0].json
  max_session_duration = 3600

  lifecycle {
    precondition {
      condition     = var.devai_web_github_repository_id != null
      error_message = "devai_web_github_repository_id is required when devai_web_deploy_enabled is true. Without it the subject cannot be pinned."
    }
  }
}

data "aws_iam_policy_document" "devai_web_deploy" {
  count = local.devai_web_enabled
  statement {
    sid       = "ReadCloudflareDeployTokenOnly"
    actions   = ["ssm:GetParameter"]
    resources = [local.devai_web_param_arn]
  }
  # SecureString decrypt, only through SSM and only for this parameter (same two conditions as the ecs-wake role).
  statement {
    sid       = "DecryptTokenViaSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.aws_region}:${local.acct}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:PARAMETER_ARN"
      values   = [local.devai_web_param_arn]
    }
  }
}

resource "aws_iam_role_policy" "devai_web_deploy" {
  count  = local.devai_web_enabled
  name   = "devai-web-cloudflare-token-read"
  role   = aws_iam_role.devai_web_deploy[0].id
  policy = data.aws_iam_policy_document.devai_web_deploy[0].json
}

# Outputs live in this file, not outputs.tf: .github/scripts/render_bootstrap_policies.py copies only main.tf, omai-deploy-role.tf, variables.tf and outputs.tf.
output "devai_web_deploy_trust_subjects" {
  description = "Exact OIDC subject allowed to assume the oh-my-ai-fe main deploy read role (environment devai-web only). Empty when the role is off."
  value       = local.devai_web_enabled == 1 ? [local.devai_web_sub] : []
}

output "devai_web_deploy_role_name" {
  description = "oh-my-ai-fe main deploy read role name. Null when the role is off."
  value       = local.devai_web_enabled == 1 ? aws_iam_role.devai_web_deploy[0].name : null
}
