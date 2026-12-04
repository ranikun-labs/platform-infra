# GitHub OIDC role for the DEV CI (dev/shared, dev/platform). Administrator bootstrap only: applied once by a human.
# CI never applies this root. Its state key (dev/github-terraform-apply) is not in any role's S3 grant.
#
# One role for every DEV Terraform CI job (PR plan, main-push plan, approved apply). Decision record:
# docs/decisions/0001-dev-ci-single-admin-role.md (Owner decision, lean operation).
#   * Permissions: AdministratorAccess. Read-only plans are enforced by the workflow (-lock=false, no apply), not by IAM.
#   * Trust: GitHub OIDC provider (existing, reused), aud sts.amazonaws.com, and sub exactly one of three environments
#     of THIS repository. The environment is the only separator between the jobs.
#
# Subjects carry immutable IDs in the form GitHub actually issues:
#   repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<name>
# Observed for dev-plan (environments/dev/release/README.md). Derived here, never taken as input.

locals {
  owner = "ranikun-labs"
  repo  = "platform-infra"
  acct  = var.aws_account_id

  sub_prefix = "repo:${local.owner}@${var.github_repository_owner_id}/${local.repo}@${var.github_repository_id}"

  # Exact subjects, no wildcard. Each is one GitHub environment:
  #   dev-infra-apply: apply job (main only, required reviewer = Owner)
  #   dev-plan-pr:     plan job on pull requests and workflow_dispatch (-lock=false)
  #   dev-plan:        plan job on main pushes (lock and plans/ writes)
  ci_subjects = [
    "${local.sub_prefix}:environment:dev-infra-apply",
    "${local.sub_prefix}:environment:dev-plan-pr",
    "${local.sub_prefix}:environment:dev-plan",
  ]
  trust_audience = "sts.amazonaws.com"
}

# The account's existing GitHub OIDC provider is reused, never created here (see variables.tf).
data "aws_iam_policy_document" "ci_trust" {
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
    # StringEquals with a list is an OR across the three exact environment subjects.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.ci_subjects
    }
  }
}

resource "aws_iam_role" "ci" {
  name                 = var.ci_role_name
  assume_role_policy   = data.aws_iam_policy_document.ci_trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

# Owner decision (2026-12-03, lean operation): DEV CI role AdministratorAccess for PR plan, push plan and apply.
# Consequence: a job that is allowed to use the dev-plan-pr environment holds the same rights as the apply role.
# PROD is out of scope; restore least privilege before PROD (see docs/decisions/0001-dev-ci-single-admin-role.md).
resource "aws_iam_role_policy_attachment" "ci_administrator" {
  role       = aws_iam_role.ci.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# ---- plans/ prefix lifecycle (optional; see README before enabling) ----------------------------------

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  count  = var.manage_plan_prefix_lifecycle ? 1 : 0
  bucket = "ranikun-dev-tfstate-${local.acct}"

  rule {
    id     = "expire-reviewed-plans"
    status = "Enabled"
    filter {
      prefix = "plans/"
    }
    expiration {
      days = 7
    }
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}
