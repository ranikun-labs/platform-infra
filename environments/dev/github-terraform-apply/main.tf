# GitHub OIDC role for the DEV CI (dev/shared, dev/platform). Administrator bootstrap only: applied once by a human.
# CI never applies this root. Its state key (dev/github-terraform-apply) is not in any role's S3 grant.
#
# One role for the DEV Terraform CI jobs that touch AWS: main-push plan and approved apply. Pull requests get no AWS
# credentials at all. Decision record: docs/decisions/0001-dev-ci-single-admin-role.md (Owner decisions 2026-12-03 and
# 2026-12-08 C안).
#   * Permissions: AdministratorAccess, capped by the permissions boundary aws_iam_policy.ci_boundary (RPL-404).
#   * Trust: GitHub OIDC provider (existing, reused), aud sts.amazonaws.com, and sub exactly one of two environments
#     of THIS repository. The environment is the only separator between the two jobs.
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
  #   dev-plan:        plan job on main pushes (lock and plans/ writes)
  # No pull_request subject: dev-plan-pr was removed (2026-12-08 C안). A PR job cannot assume this role.
  ci_subjects = [
    "${local.sub_prefix}:environment:dev-infra-apply",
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
    # One DEV CI role. StringEquals with a list is an OR across its two exact environment subjects (dev-plan, dev-infra-apply).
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
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

# Owner decision (2026-12-03, lean operation; amended 2026-12-08 C안): DEV CI role AdministratorAccess for the main-push
# plan and the approved apply. Consequence: any job that can use the dev-plan environment (main push) holds apply-level
# rights. The role is never offered to pull request runs (no pull_request subject). PROD is out of scope; restore least
# privilege before PROD (see docs/decisions/0001-dev-ci-single-admin-role.md).
resource "aws_iam_role_policy_attachment" "ci_administrator" {
  role       = aws_iam_role.ci.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# ---- IAM write cap for the CI role (RPL-404) --------------------------------------------------------------------------
# Permissions boundary = upper limit on the role. Effective rights = AdministratorAccess ∩ this boundary.
# This is a MISTAKE guard, not a defence against a malicious or compromised merge. It does not stop the escapes listed
# in README "IAM write cap" (new unbounded role + admin + assume, other roles' boundaries, IAM users, trust edits, etc.).
#   * Allow * on *: every action the admin policy grants stays allowed, so the plans of shared/platform are unchanged.
#   * Deny: policy writes (Create, CreateVersion, Delete, DeleteVersion, SetDefault, Tag, Untag) under /dev-boundary/
#     (release and migrate boundaries) and under /ci-boundary/ (this boundary itself).
#   * Deny: changes to the CI role's own boundary, trust and inline or attached policies.
# The boundary sits on /ci-boundary/, so the Deny above covers its own versions and deletion.
locals {
  ci_boundary_name = "ranikun-dev-terraform-ci-boundary"
  ci_boundary_path = "/ci-boundary/"
  ci_role_arn      = "arn:aws:iam::${local.acct}:role/${var.ci_role_name}"
}

data "aws_iam_policy_document" "ci_boundary" {
  statement {
    sid       = "UpperBoundAllowAll"
    effect    = "Allow"
    actions   = ["*"]
    resources = ["*"]
  }
  statement {
    sid    = "DenyBoundaryPolicyEdits"
    effect = "Deny"
    actions = [
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:SetDefaultPolicyVersion",
      "iam:TagPolicy",
      "iam:UntagPolicy",
    ]
    resources = [
      "arn:aws:iam::${local.acct}:policy/dev-boundary/*",
      "arn:aws:iam::${local.acct}:policy${local.ci_boundary_path}*",
    ]
  }
  statement {
    sid    = "DenySelfRoleBoundaryAndPolicyEdits"
    effect = "Deny"
    actions = [
      "iam:PutRolePermissionsBoundary",
      "iam:DeleteRolePermissionsBoundary",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:UpdateAssumeRolePolicy",
    ]
    resources = [local.ci_role_arn]
  }
}

resource "aws_iam_policy" "ci_boundary" {
  name        = local.ci_boundary_name
  path        = local.ci_boundary_path
  description = "Permissions boundary for the DEV Terraform CI role (RPL-404). Caps IAM writes; see main.tf."
  policy      = data.aws_iam_policy_document.ci_boundary.json
  tags        = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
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

# ---- GitHub repo settings state role (RPL-393 F2, Owner decision 2026-12-08: dedicated OIDC role) -------------------
# Used only by the GitHub repo settings workflows (.github/workflows/dev-github-settings-*.yml) to read and write the
# Terraform state of environments/dev/github-repo-settings. It has NO infrastructure permission.
#   * Trust: the same OIDC provider, aud sts.amazonaws.com, and ONE subject: the environment dev-github-settings of this
#     repository. Immutable IDs, same form as the CI role above. No branch, no ref, no wildcard.
#   * Permissions: the state object and its lock object only (key below). Nothing else in the bucket.
#   * Permissions boundary: none. This role has no boundary (the CI role above does, aws_iam_policy.ci_boundary). Its reach
#     is limited by its inline policy only.
#   * KMS: UNKNOWN. The bucket's encryption key is not readable from this session. No kms:* statement is granted.
#     If the bucket uses a CMK, a follow-up grants Encrypt and Decrypt on that one key only.
# The apply of this root (which creates this role) is a separate Owner approval, like every change to this bootstrap root.

locals {
  github_settings_sub       = "${local.sub_prefix}:environment:dev-github-settings"
  github_settings_bucket    = "ranikun-dev-tfstate-${local.acct}"
  github_settings_state_key = "dev/github-repo-settings/terraform.tfstate"
}

data "aws_iam_policy_document" "github_settings_trust" {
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
      values   = [local.github_settings_sub]
    }
  }
}

resource "aws_iam_role" "github_settings_state" {
  name                 = var.github_settings_role_name
  assume_role_policy   = data.aws_iam_policy_document.github_settings_trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

data "aws_iam_policy_document" "github_settings_state" {
  # Terraform's S3 backend with use_lockfile writes "<key>.tflock" next to the state object and deletes it on unlock.
  # DeleteObject is granted on the lock object only: the state object is never deleted by this role.
  statement {
    sid     = "StateObjectAndLock"
    actions = ["s3:GetObject", "s3:PutObject"]
    resources = [
      "arn:aws:s3:::${local.github_settings_bucket}/${local.github_settings_state_key}",
      "arn:aws:s3:::${local.github_settings_bucket}/${local.github_settings_state_key}.tflock",
    ]
  }
  statement {
    sid       = "DeleteOwnLockOnly"
    actions   = ["s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.github_settings_bucket}/${local.github_settings_state_key}.tflock"]
  }
  # ListBucket is limited to this prefix only.
  statement {
    sid       = "ListOwnPrefixOnly"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.github_settings_bucket}"]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/github-repo-settings", "dev/github-repo-settings/*"]
    }
  }
}

resource "aws_iam_role_policy" "github_settings_state" {
  name   = "github-settings-state"
  role   = aws_iam_role.github_settings_state.id
  policy = data.aws_iam_policy_document.github_settings_state.json
}
