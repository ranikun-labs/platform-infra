# GitHub OIDC roles for the DEV roots (dev/shared, dev/platform). Administrator bootstrap only: applied once by a human.
# CI never applies this root. Its state key (dev/github-terraform-apply) is not in any role's S3 grant.
#
# Three roles, one purpose each:
#   * apply:     AdministratorAccess (Owner risk acceptance 2026-12-03). Assumed only by the dev-infra-apply environment.
#   * pr_plan:   read-only plan for pull requests. State read only. No lock writes (the plan runs with -lock=false).
#   * push_plan: plan for main pushes. State read/write (lock files) and write to the plans/ prefix only.
# pr_plan and push_plan both come from environment dev-plan, so the sub alone cannot tell them apart. Their trust adds
# the ref claim: pull request refs match refs/pull/*/merge, and push_plan requires refs/heads/main exactly.
#
# Subjects carry immutable IDs in the form GitHub actually issues:
#   repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<name>
# Observed for dev-plan (environments/dev/release/README.md). Derived here, never taken as input.

locals {
  owner      = "ranikun-labs"
  repo       = "platform-infra"
  acct       = var.aws_account_id
  state_name = "ranikun-dev-tfstate-${local.acct}"
  state_arn  = "arn:aws:s3:::${local.state_name}"

  sub_prefix         = "repo:${local.owner}@${var.github_repository_owner_id}/${local.repo}@${var.github_repository_id}"
  apply_subject      = "${local.sub_prefix}:environment:dev-infra-apply"
  plan_subject       = "${local.sub_prefix}:environment:dev-plan"
  trust_audience     = "sts.amazonaws.com"
  pr_plan_ref        = "refs/pull/*/merge"
  push_plan_ref      = "refs/heads/main"
  plan_prefix        = "plans/*"
  state_dev_prefixes = ["dev/shared/*", "dev/platform/*"]
}

# ---- Trust documents ----------------------------------------------------------------------------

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
      values   = [local.trust_audience]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.apply_subject]
    }
  }
}

data "aws_iam_policy_document" "pr_plan_trust" {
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
      values   = [local.plan_subject]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:ref"
      values   = [local.pr_plan_ref]
    }
  }
}

data "aws_iam_policy_document" "push_plan_trust" {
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
      values   = [local.plan_subject]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:ref"
      values   = [local.push_plan_ref]
    }
  }
}

# ---- Roles -----------------------------------------------------------------------------------------

resource "aws_iam_role" "apply" {
  name                 = var.apply_role_name
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

# Owner 위험 수용(2026-12-03): DEV apply 역할 AdministratorAccess. 범위: main에서 Owner가 승인한 실행까지. 실행마다
# dev-infra-apply Owner 승인으로 통제한다. PROD 전 최소 권한으로 복귀한다.
resource "aws_iam_role_policy_attachment" "apply_administrator" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_role" "pr_plan" {
  name                 = var.pr_plan_role_name
  assume_role_policy   = data.aws_iam_policy_document.pr_plan_trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

resource "aws_iam_role" "push_plan" {
  name                 = var.push_plan_role_name
  assume_role_policy   = data.aws_iam_policy_document.push_plan_trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

# Both plan roles: read-only AWS account view, never secret values, and S3 scoped to the state bucket.
data "aws_iam_policy_document" "plan_secret_deny" {
  statement {
    sid       = "DenySecretValues"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:BatchGetSecretValue"]
    resources = ["*"]
  }
}

# S3 denies override ReadOnlyAccess (which reads every bucket). Objects outside the allowed prefixes are denied.
data "aws_iam_policy_document" "pr_plan_s3_deny" {
  statement {
    sid           = "DenyS3OutsideDevStateObjects"
    effect        = "Deny"
    actions       = ["s3:*"]
    not_resources = [local.state_arn, "${local.state_arn}/dev/*"]
  }
  statement {
    sid         = "DenyStateBucketAdministration"
    effect      = "Deny"
    actions     = ["s3:*"]
    not_actions = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources   = [local.state_arn]
  }
}

# The push role also writes plans/ objects, so plans/* is excluded from its deny.
data "aws_iam_policy_document" "push_plan_s3_deny" {
  statement {
    sid           = "DenyS3OutsideStateAndPlanObjects"
    effect        = "Deny"
    actions       = ["s3:*"]
    not_resources = [local.state_arn, "${local.state_arn}/dev/*", "${local.state_arn}/plans/*"]
  }
  statement {
    sid         = "DenyStateBucketAdministration"
    effect      = "Deny"
    actions     = ["s3:*"]
    not_actions = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources   = [local.state_arn]
  }
}

data "aws_iam_policy_document" "pr_plan_inline" {
  source_policy_documents = [data.aws_iam_policy_document.plan_secret_deny.json, data.aws_iam_policy_document.pr_plan_s3_deny.json]
  statement {
    sid       = "StateReadOnly"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_arn}/dev/*"]
  }
  statement {
    sid       = "StateListReadOnly"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/*"]
    }
  }
}

data "aws_iam_policy_document" "push_plan_inline" {
  source_policy_documents = [data.aws_iam_policy_document.plan_secret_deny.json, data.aws_iam_policy_document.push_plan_s3_deny.json]
  statement {
    sid       = "StateReadWriteForLocks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for p in local.state_dev_prefixes : "${local.state_arn}/${p}"]
  }
  statement {
    sid       = "StateListForDevRoots"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = local.state_dev_prefixes
    }
  }
  statement {
    sid       = "WriteReviewedPlansOnly"
    actions   = ["s3:PutObject"]
    resources = ["${local.state_arn}/plans/*"]
  }
}

resource "aws_iam_role_policy_attachment" "pr_plan_readonly" {
  role       = aws_iam_role.pr_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "pr_plan" {
  name   = "dev-terraform-pr-plan-scope"
  role   = aws_iam_role.pr_plan.id
  policy = data.aws_iam_policy_document.pr_plan_inline.json
}

resource "aws_iam_role_policy_attachment" "push_plan_readonly" {
  role       = aws_iam_role.push_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "push_plan" {
  name   = "dev-terraform-push-plan-scope"
  role   = aws_iam_role.push_plan.id
  policy = data.aws_iam_policy_document.push_plan_inline.json
}

# ---- plans/ prefix lifecycle (optional; see README before enabling) ----------------------------------

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  count  = var.manage_plan_prefix_lifecycle ? 1 : 0
  bucket = local.state_name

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
