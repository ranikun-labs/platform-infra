# GitHub OIDC roles for the DEV roots (dev/shared, dev/platform). Administrator bootstrap only: applied once by a human.
# CI never applies this root. Its state key (dev/github-terraform-apply) is not in any role's S3 grant.
#
# Three roles, one purpose each. Each role is bound to ONE GitHub environment, so the exact sub is the separator.
#   * apply:     AdministratorAccess (Owner risk acceptance 2026-12-03). Environment dev-infra-apply (main only).
#   * pr_plan:   read-only plan for pull requests. Environment dev-plan-pr (PR refs allowed). No lock writes (-lock=false).
#   * push_plan: plan for main pushes. Environment dev-plan (main only). State read/write (locks), plans/ write only.
# No ref condition is used: the IAM ref condition key for GitHub OIDC was not verified, so trust is sub + aud only.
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
  pr_plan_subject    = "${local.sub_prefix}:environment:dev-plan-pr"
  push_plan_subject  = "${local.sub_prefix}:environment:dev-plan"
  trust_audience     = "sts.amazonaws.com"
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
      values   = [local.pr_plan_subject]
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
      values   = [local.push_plan_subject]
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

# S3 denies override ReadOnlyAccess (which reads every bucket). One action form per statement: Action OR NotAction.
# Backends use S3 native locking (use_lockfile = true): lock object = <state key>.tflock. No DynamoDB table.
locals {
  state_keys = {
    shared   = "dev/shared/terraform.tfstate"
    platform = "dev/platform/terraform.tfstate"
  }
  state_lock_arns = [for k in values(local.state_keys) : "${local.state_arn}/${k}.tflock"]
  state_file_arns = [for k in values(local.state_keys) : "${local.state_arn}/${k}"]
  # Exact s3:prefix values the PR plan role may list. The S3 backend lists env:/ for workspace discovery even with
  # -lock=false (probed against the backend, see README). No other listing is needed.
  pr_plan_list_prefixes = concat(["env:/"], values(local.state_keys), [for k in values(local.state_keys) : "${k}.tflock"])
}

data "aws_iam_policy_document" "pr_plan_s3_deny" {
  # Objects outside the dev/ state prefix (including plans/) are denied for every S3 action.
  # ReadOnlyAccess reads every bucket and every dev/ state key. Only the two root state files and their lock objects
  # stay reachable; the bucket ARN is excluded so that prefix-scoped listing (below) can still work.
  statement {
    sid           = "DenyS3OutsideRootStateObjects"
    effect        = "Deny"
    actions       = ["s3:*"]
    not_resources = concat([local.state_arn], local.state_file_arns, local.state_lock_arns)
  }
  # Bucket-level administration (policy, ACL, versioning, delete) is denied. Only list and location stay allowed.
  statement {
    sid         = "DenyStateBucketAdministration"
    effect      = "Deny"
    not_actions = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources   = [local.state_arn]
  }
  # Listing is allowed only for the exact prefixes in local.pr_plan_list_prefixes. StringNotLike also matches an absent
  # s3:prefix (unprefixed listing), so plans/ keys cannot be enumerated. ListBucketVersions is denied too.
  statement {
    sid       = "DenyListOutsideRootPrefixes"
    effect    = "Deny"
    actions   = ["s3:ListBucket", "s3:ListBucketVersions"]
    resources = [local.state_arn]
    condition {
      test     = "StringNotLike"
      variable = "s3:prefix"
      values   = local.pr_plan_list_prefixes
    }
  }
}

# The push role writes plans/ and lock objects only. State files are read-only for it.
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
    not_actions = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources   = [local.state_arn]
  }
  statement {
    sid       = "DenyStateFileWrites"
    effect    = "Deny"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = local.state_file_arns
  }
}

data "aws_iam_policy_document" "pr_plan_inline" {
  source_policy_documents = [data.aws_iam_policy_document.plan_secret_deny.json, data.aws_iam_policy_document.pr_plan_s3_deny.json]
  # Read the two root state files and their lock objects only (lock is disabled for PR plans, so reads only).
  statement {
    sid       = "StateReadOnly"
    actions   = ["s3:GetObject"]
    resources = concat(local.state_file_arns, local.state_lock_arns)
  }
  statement {
    sid       = "StateListReadOnly"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringEquals"
      variable = "s3:prefix"
      values   = local.pr_plan_list_prefixes
    }
  }
}

data "aws_iam_policy_document" "push_plan_inline" {
  source_policy_documents = [data.aws_iam_policy_document.plan_secret_deny.json, data.aws_iam_policy_document.push_plan_s3_deny.json]
  statement {
    sid       = "StateReadForPlan"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_arn}/dev/*"]
  }
  statement {
    sid       = "StateLockWritesOnly"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = local.state_lock_arns
  }
  statement {
    sid       = "StateListForDevRoots"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/*"]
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

# Kept deliberately (fallback option): an explicit Describe/List/Get list for every service the dev roots refresh is
# not yet inventoried, and an incomplete list fails plan refresh. S3 reads and writes outside the two root state
# files and plans/ are denied by DenyS3OutsideStateAndPlanObjects (every bucket), so ReadOnlyAccess cannot read
# other S3 objects. Non-S3 reads from ReadOnlyAccess remain (GetSecretValue is denied). See README.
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
