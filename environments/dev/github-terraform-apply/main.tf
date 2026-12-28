# GitHub OIDC role for the DEV CI (dev/shared, dev/platform). Administrator bootstrap only: applied once by a human.
# CI never applies this root. Its state key (dev/github-terraform-apply) is not in any role's S3 grant.
#
# DEV ONLY (never PROD). Two roles for the DEV Terraform CI jobs that touch AWS:
#   * ranikun-dev-terraform-ci: admin role, approved apply (dev-infra-apply). Trust keeps dev-plan until the split (below).
#   * ranikun-dev-terraform-plan: read-only plan role (RPL-499), trust = dev-plan only. Pull requests get no AWS credentials. Decision record: docs/decisions/0001-dev-ci-single-admin-role.md (Owner decisions 2026-12-03 and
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
  # RPL-499: when plan_role_split_enabled is true, dev-plan is removed from this admin trust (the plan job then gets
  # only the plan role below). Default false: no change to the admin trust until the workflows are switched.
  ci_subjects = var.plan_role_split_enabled ? [
    "${local.sub_prefix}:environment:dev-infra-apply",
    ] : [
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
  # RPL-636: CI never needs a runtime parameter value. The shared and platform roots own no parameter under /ranikun/dev/.
  # Same limit as above: a mistake guard, not a defence against a malicious merge.
  statement {
    sid       = "DenyRuntimeParameterReads"
    effect    = "Deny"
    actions   = ["ssm:GetParameter*"]
    resources = ["arn:aws:ssm:${var.aws_region}:${local.acct}:parameter/ranikun/dev/*"]
  }
  # GetParametersByPath is authorized on the parent path, so the name Deny above does not stop it. No CI root uses it.
  statement {
    sid       = "DenyParameterReadsByPath"
    effect    = "Deny"
    actions   = ["ssm:GetParametersByPath"]
    resources = ["arn:aws:ssm:${var.aws_region}:${local.acct}:parameter*"]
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
  # platform-infra#68: the approved settings plan file is stored under plans/github-settings/ (Put) and read back (Get).
  # Put and Get only: no Delete and no List on this prefix. SSE-S3 bucket, so no KMS statement and no SSE condition.
  statement {
    sid       = "GithubSettingsPlanObjects"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["arn:aws:s3:::${local.github_settings_bucket}/plans/github-settings/*"]
  }
}

resource "aws_iam_role_policy" "github_settings_state" {
  name   = "github-settings-state"
  role   = aws_iam_role.github_settings_state.id
  policy = data.aws_iam_policy_document.github_settings_state.json
}

# ---- Plan-only role for the DEV plan job (RPL-499). DEV ONLY, never PROD. ----------------------------------------------
# Used only by the plan job of dev-platform-plan.yml and dev-shared-plan.yml (environment dev-plan, main push). The
# plan workflows pass DEV_PLAN_ROLE_ARN only after the workflow switch PR is merged (after this root is applied and the
# variable is set). Until then they pass DEV_TERRAFORM_CI_ROLE_ARN. This root creates the role only.
#   * Trust: the same OIDC provider, aud sts.amazonaws.com, ONE subject: environment dev-plan (immutable IDs).
#   * Permissions: AWS managed ReadOnlyAccess, plus the inline policy below. ReadOnlyAccess contains s3:Get* and s3:List*
#     on every bucket, so the inline Allow alone is NOT a limit. The effective limit is the explicit Deny statements:
#       - s3:GetObject* on every object except the two state objects and their two .tflock objects (any bucket).
#       - s3:ListBucket on the state bucket unless the prefix is dev/platform, dev/shared, or env:/ (the backend's
#         workspace listing prefix; exact value, no wildcard).
#       - state object PutObject and DeleteObject except the two .tflock objects and plans/ (state bucket).
#   * Explicit Deny also: IAM writes and PassRole, sts:AssumeRole, secret and SSM value reads, and data-body reads
#     (DynamoDB items, log events, SQS messages, Kinesis records, ECR image layers, EC2 password data, Athena results,
#     KMS Decrypt).
#   * Permissions boundary: the same ci_boundary as the CI role above (aws_iam_policy.ci_boundary). It allows everything
#     except its own Deny statements: edits to policies under /dev-boundary/ and /ci-boundary/, changes to the CI role
#     itself, and SSM reads (RPL-636). The real caps are the inline Deny statements.
#   * Lock: the backend uses use_lockfile = true, so the lock is the object "<state key>.tflock" in the state bucket.
#     Checked: environments/dev/{platform,shared}/versions.tf (key and use_lockfile). No DynamoDB lock table.
#   * Plan files: the plan job uploads plans/<root>/<run>-<attempt>.tfplan (.github/actions/dev-terraform-plan/action.yml).
#     Checked: the only plan root names are platform and shared (action rejects other roots).
#   * Secrets: no data source or resource in environments/dev/{platform,shared} or modules/ reads a secret value, so that
#     Deny is unconditional. The platform root looks up the ARN of one secret by name (DescribeSecret, metadata only).
#   * SSM: refresh of an aws_ssm_parameter calls ssm:GetParameter. The platform root owns exactly six (RPL-557, the operator
#     CLI target: account ID, role ARN, region, table names; type String, no secret). Only GetParameter on those six exact
#     names is left out of the Deny. Every other name and every other read (GetParameters, GetParametersByPath,
#     GetParameterHistory) stays denied. A new aws_ssm_parameter in platform or shared breaks the next plan until it is added.
#   * Data-body reads: the data sources in platform and shared read metadata only (caller identity, policy documents, IAM
#     role and policy lookups, DescribeSecret).
#     The resources that refresh could read bodies from are DynamoDB tables (DescribeTable), log groups, SQS queues
#     (attributes only), and ECR repositories (no image reads). No plan root needs a Denied read. Checked 2026-12-11 by grep.
#   * KMS: the state bucket uses SSE-S3 (AES256), so no KMS key is needed to read state. Value confirmed on 2026-12-11
#     with s3api get-bucket-encryption (value reported by the coordinator; this writer session made no AWS call).
#     kms:Decrypt is therefore denied.
#   * Known limits (not removed here): lambda:GetFunction and ecs:DescribeTaskDefinition can expose environment variables
#     (refresh needs them, so they stay allowed). The new role can Put and Delete the .tflock that the apply job uses,
#     so it could delete a lock held by a running apply. See README "Plan-only role".

locals {
  plan_role_sub = "${local.sub_prefix}:environment:dev-plan"

  plan_state_keys = [
    "dev/platform/terraform.tfstate",
    "dev/shared/terraform.tfstate",
  ]
  plan_lock_arns  = [for k in local.plan_state_keys : "arn:aws:s3:::${local.github_settings_bucket}/${k}.tflock"]
  plan_state_arns = [for k in local.plan_state_keys : "arn:aws:s3:::${local.github_settings_bucket}/${k}"]
  # Same names as devai_grant_params in environments/dev/platform/devai-grant-operator.tf (checked by a test).
  plan_readable_parameter_arns = [
    for n in ["account-status-table", "aws-account-id", "handoff-table", "identity-table", "operator-role-arn", "region"] :
    "arn:aws:ssm:${var.aws_region}:${local.acct}:parameter/dev/platform/devai-grant/${n}"
  ]
  plan_file_arns = [
    "arn:aws:s3:::${local.github_settings_bucket}/plans/platform/*",
    "arn:aws:s3:::${local.github_settings_bucket}/plans/shared/*",
  ]
}

data "aws_iam_policy_document" "plan_trust" {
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
      values   = [local.plan_role_sub]
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = var.plan_role_name
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap", Scope = "dev-plan-only" }
}

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan" {
  # Allow side. Effective only where no explicit Deny below applies (ReadOnlyAccess is wider; see header).
  statement {
    sid       = "StateRead"
    actions   = ["s3:GetObject"]
    resources = concat(local.plan_state_arns, local.plan_lock_arns)
  }
  statement {
    sid       = "LockWriteAndRelease"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = local.plan_lock_arns
  }
  statement {
    sid       = "PlanFilePut"
    actions   = ["s3:PutObject"]
    resources = local.plan_file_arns
  }
  # "env:/" is the S3 backend workspace listing prefix (Workspaces() calls ListObjectsV2 with it). Exact value only.
  statement {
    sid       = "ListOwnPrefixesOnly"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.github_settings_bucket}"]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["dev/platform", "dev/platform/*", "dev/shared", "dev/shared/*", "env:/"]
    }
  }

  # ---- explicit Deny (wins over ReadOnlyAccess and the Allow above) ----
  statement {
    sid       = "DenyIamWrites"
    effect    = "Deny"
    actions   = ["iam:Create*", "iam:Put*", "iam:Attach*", "iam:Detach*", "iam:Delete*", "iam:Update*", "iam:Add*", "iam:Remove*", "iam:Tag*", "iam:Untag*", "iam:Set*", "iam:Enable*", "iam:Disable*", "iam:Upload*", "iam:Import*", "iam:Reset*", "iam:Change*", "iam:PassRole"]
    resources = ["*"]
  }
  statement {
    sid       = "DenyAssumeRole"
    effect    = "Deny"
    actions   = ["sts:AssumeRole"]
    resources = ["*"]
  }
  # Every object write or delete in the state bucket is denied except the two lock objects and the plans/ prefixes.
  statement {
    sid     = "DenyStateObjectWrites"
    effect  = "Deny"
    actions = ["s3:PutObject", "s3:DeleteObject"]
    # NotResource only: IAM rejects Resource and NotResource in one statement.
    not_resources = concat(local.plan_lock_arns, local.plan_file_arns)
  }
  # Object reads in ANY bucket are denied except the two state objects and their locks (NotResource only, no Resource,
  # so this applies across buckets, including cross-account buckets reached by ReadOnlyAccess).
  statement {
    sid           = "DenyObjectReadsExceptPlanState"
    effect        = "Deny"
    actions       = ["s3:GetObject*"]
    not_resources = concat(local.plan_state_arns, local.plan_lock_arns)
  }
  # ListBucket on the state bucket is allowed only for the two state prefixes. A missing prefix is denied too.
  statement {
    sid       = "DenyStateBucketListOutsidePrefixes"
    effect    = "Deny"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.github_settings_bucket}"]
    condition {
      test     = "StringNotLike"
      variable = "s3:prefix"
      values   = ["dev/platform", "dev/platform/*", "dev/shared", "dev/shared/*", "env:/"]
    }
  }
  # Data-body reads. No plan root needs them (see the header of this block).
  statement {
    sid    = "DenyDataBodyReads"
    effect = "Deny"
    actions = [
      "kms:Decrypt",
      "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan",
      "dynamodb:PartiQLSelect", "dynamodb:GetRecords",
      "logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery", "logs:GetQueryResults",
      "ec2:GetPasswordData",
      "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
      "sqs:ReceiveMessage",
      "kinesis:GetRecords", "kinesis:GetShardIterator",
      "athena:GetQueryResults",
    ]
    resources = ["*"]
  }
  # Secret and parameter values (see the header of this block). "?*" needs at least one more character, so it covers
  # GetParameters, GetParametersByPath, GetParameterHistory and any later GetParameter<x>, but not GetParameter itself.
  statement {
    sid       = "DenySecretAndParameterValues"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue", "ssm:GetParameter?*"]
    resources = ["*"]
  }
  # GetParameter is denied on everything except the six parameters the platform root owns (NotResource only, exact names).
  statement {
    sid           = "DenyParameterReadExceptOwnTargets"
    effect        = "Deny"
    actions       = ["ssm:GetParameter"]
    not_resources = local.plan_readable_parameter_arns
  }
}

resource "aws_iam_role_policy" "plan" {
  name   = "dev-plan-state-lock-and-deny"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan.json
}

output "plan_role_arn" {
  description = "DEV plan-only role ARN (RPL-499). Value for DEV_PLAN_ROLE_ARN after the workflow switch. Not yet used by any workflow."
  value       = aws_iam_role.plan.arn
}

output "plan_trust_subjects" {
  description = "Exact OIDC subjects allowed to assume the DEV plan-only role: only dev-plan."
  value       = [local.plan_role_sub]
}
