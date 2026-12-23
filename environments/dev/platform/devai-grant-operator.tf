# RPL-537: CLI-only IAM role for the DEVAI grant operator CLI (platform-services PR #100, dev-ai-grant-cli).
# RPL-446: the same role also runs the CLI's DynamoDB mode (platform-services PR #111 @ 906e18e). Adds one SSM
# parameter (identity-table) and two identity-table actions. Nothing else changes.
# Goal: the Owner can run `grant --account-id <uuid>` against DEV with a role that holds only what the CLI uses.
# Default OFF (devai_grant_operator_enabled = false): no role, policy, parameter or data source is planned, and the
# policy JSON output is byte-identical to before RPL-446 (the identity parts are added only when the identity table name is set).
#
# Evidence (platform-services PR #100 @ 91a0e8c, TrustedDevTarget / DevAiGrantCommand / DynamoAccountStatusMirrorAdapter):
#   * SSM (JPA mode): the CLI reads exactly seven String parameters under /dev/platform/devai-grant/ (GetParameter, no decryption).
#   * SSM (DynamoDB mode, PR #111 @ 906e18e, TrustedDevTarget.DYNAMODB_PATHS): six of the seven plus identity-table.
#     aurora-host and aurora-database are not read in this mode. They are planned only when both values are given.
#   * DynamoDB account-status (PR #111 @ 906e18e, DynamoAccountStatusStoreAdapter.java:66 read, :215 commitOperatorGrant
#     UpdateItem): GetItem (consistent read) and UpdateItem. The grant transaction has no ConditionCheckItem on account-status.
#   * DynamoDB identity (PR #111 @ 906e18e, DynamoAccountStatusStoreAdapter.java:217 pendingCheck, :218 audit put):
#     ConditionCheckItem (revoke-pending marker check) and PutItem (DEV_AI_GRANT audit row). The grant path makes no
#     GetItem on identity: DynamoGrantPendingAdapter has no caller in the grant path. So identity gets no GetItem.
#     DynamoDB TransactWriteItems is authorized per item action (PutItem, UpdateItem, ConditionCheckItem), so those three are the set.
#   * RPL-537 follow-up (platform-services dev @ 9fcd94f), DynamoDB mode only:
#     - find-account (DynamoAccountLookupPort): GetItem on identity pk EMAIL#<index>, GetItem on account-status, and
#       GetSecretValue on the email index HMAC key (SecretsManagerSecretFetcher).
#     - revoke (DynamoAccountStatusStoreAdapter.revokeDevAiByOperator, resolveRevokePending): UpdateItem on account-status
#       with PutItem on identity, then ConditionCheckItem on account-status with UpdateItem on identity pk REVOKE_PENDING#<id>.
#       An account without an access value (platform-services PR #146 @ 10af1fd) adds ConditionCheckItem on identity pk ACCT#<id>, sk PROFILE.
#     - No KMS action: the tables and the secret use AWS managed keys. No Query, Scan or DeleteItem call exists in the CLI.
#   * Aurora: the CLI reads PLATFORM_IDENTITY_DATASOURCE_USERNAME/PASSWORD from its environment (no IAM DB auth, no
#     Secrets Manager call in the CLI). Aurora has IAM database authentication OFF (live check). Per the Owner-side scope
#     decision, NO Aurora permission (rds-db:connect, secretsmanager) is added here. A follow-up commit adds it after approval.
#   * STS GetCallerIdentity needs no IAM permission.
# Not in this file: security groups / network reachability to Aurora, the apply, the grant itself.
# The permission boundary (release-boundaries, dev-platform-devai-grant-operator) is a ceiling and must also allow the
# identity actions. Its identity statement is added only when the identity table name is set there too.

variable "devai_grant_operator_enabled" {
  description = "RPL-537: creates the DEVAI grant operator role, its inline policy and the /dev/platform/devai-grant/* SSM parameters. Default false plans nothing. Enabling needs the Owner Apply gate (README)."
  type        = bool
  default     = false
}

variable "devai_grant_operator_trusted_principal_arns" {
  description = "Owner SSO role ARNs allowed to assume the operator role. Exact ARNs only (AWSReservedSSO_* roles of this DEV account, checked at plan); no wildcard, no root, no user. Empty: the plan looks up the one admin SSO role of this account and fails unless it finds exactly one."
  type        = list(string)
  default     = []
  validation {
    condition = alltrue([
      for a in var.devai_grant_operator_trusted_principal_arns :
      can(regex("^arn:aws:iam::[0-9]{12}:role/aws-reserved/sso\\.amazonaws\\.com/(.+/)?AWSReservedSSO_[A-Za-z0-9_+=,.@-]+$", a)) && !can(regex("[*?]", a))
    ])
    error_message = "devai_grant_operator_trusted_principal_arns must be exact AWS SSO role ARNs (arn:aws:iam::<12 digits>:role/aws-reserved/sso.amazonaws.com/.../AWSReservedSSO_<name>). No wildcard, no root."
  }
}

variable "devai_grant_operator_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-devai-grant-operator (release-boundaries output devai_grant_operator_boundary_arn). Null: built from the account ID and the fixed name, and the plan fails if the policy does not exist."
  type        = string
  default     = null
  validation {
    condition     = var.devai_grant_operator_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-devai-grant-operator$", var.devai_grant_operator_permissions_boundary_arn))
    error_message = "devai_grant_operator_permissions_boundary_arn must be the dev-platform-devai-grant-operator boundary ARN under /dev-boundary/."
  }
}

variable "devai_grant_aurora_host" {
  description = "Writer endpoint of the DEV Aurora cluster (shared root output database_endpoint). Stored in SSM aurora-host. Only the CLI JPA mode reads it; empty (with the database) creates neither parameter. The cluster lives in another root, so it is passed in, not duplicated."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_grant_aurora_host == "" || can(regex("^[A-Za-z0-9.-]+$", var.devai_grant_aurora_host))
    error_message = "devai_grant_aurora_host must be a plain host name (no scheme, port or path)."
  }
}

variable "devai_grant_aurora_database" {
  description = "Aurora database name the CLI connects to (shared root database_name). Stored in SSM aurora-database. Set it together with devai_grant_aurora_host or leave both empty."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_grant_aurora_database == "" || can(regex("^[A-Za-z0-9_-]+$", var.devai_grant_aurora_database))
    error_message = "devai_grant_aurora_database must match [A-Za-z0-9_-]+ (the CLI URL pattern)."
  }
}

variable "devai_grant_operator_identity_table_name" {
  description = "RPL-446: DEV Dev AI identity table name (identity-lambda root). Stored in SSM identity-table and granted only the item actions of the CLI's DynamoDB mode. Required when devai_grant_operator_enabled is true. Null adds no identity parameter or action. Same name as release-boundaries identity_lambda_identity_table_name."
  type        = string
  default     = null
  validation {
    condition     = var.devai_grant_operator_identity_table_name == null || can(regex("^[A-Za-z0-9_.-]+$", var.devai_grant_operator_identity_table_name))
    error_message = "devai_grant_operator_identity_table_name must be a plain DynamoDB table name ([A-Za-z0-9_.-]+)."
  }
}

variable "devai_grant_operator_email_hmac_secret_arn" {
  description = "RPL-537: exact ARN of the DEV secret ranikun/dev/identity/devai-email-hmac-key (created by the identity-lambda root), including the 6-character suffix. find-account reads it. An ARN, not the secret value. Null: the plan looks the secret up by name (metadata only)."
  type        = string
  default     = null
  validation {
    condition     = var.devai_grant_operator_email_hmac_secret_arn == null || can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:ranikun/dev/identity/devai-email-hmac-key-[A-Za-z0-9]{6}$", var.devai_grant_operator_email_hmac_secret_arn))
    error_message = "devai_grant_operator_email_hmac_secret_arn must be the exact ranikun/dev/identity/devai-email-hmac-key secret ARN with its 6-character suffix (no wildcard, no JSON-key suffix)."
  }
}

data "aws_caller_identity" "devai_grant" {
  count = var.devai_grant_operator_enabled ? 1 : 0
}

# RPL-557: account-specific inputs that were left empty are read from AWS at plan, so no one has to rewrite the secret
# tfvars. Metadata reads only (ListRoles, GetPolicy, DescribeSecret). An input that is set wins, and its lookup is skipped.
# The name pattern is broad on purpose (this repository is public). The precondition on the role requires exactly one match,
# so a second admin SSO role stops the plan instead of being trusted.
data "aws_iam_roles" "devai_grant_admin_sso" {
  count       = var.devai_grant_operator_enabled && length(var.devai_grant_operator_trusted_principal_arns) == 0 ? 1 : 0
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
  name_regex  = "^AWSReservedSSO_[A-Za-z0-9+=,.@-]*Admin[A-Za-z0-9+=,.@-]*_[0-9a-f]{16}$"
}

data "aws_iam_policy" "devai_grant_boundary" {
  count = var.devai_grant_operator_enabled && var.devai_grant_operator_permissions_boundary_arn == null ? 1 : 0
  arn   = "arn:aws:iam::${local.devai_grant_account_id}:policy/dev-boundary/${local.devai_grant_role_name}"
}

data "aws_secretsmanager_secret" "devai_grant_email_hmac" {
  count = var.devai_grant_operator_enabled && var.devai_grant_operator_email_hmac_secret_arn == null ? 1 : 0
  name  = "ranikun/dev/identity/devai-email-hmac-key"
}

locals {
  devai_grant_role_name  = "${local.platform_table_env}-platform-devai-grant-operator"
  devai_grant_param_root = "/${local.platform_table_env}/platform/devai-grant"
  devai_grant_account_id = try(data.aws_caller_identity.devai_grant[0].account_id, "")

  # Given value, or the value read from AWS. The preconditions on the role check these, wherever they came from.
  devai_grant_trusted_arns     = length(var.devai_grant_operator_trusted_principal_arns) > 0 ? var.devai_grant_operator_trusted_principal_arns : sort(flatten(data.aws_iam_roles.devai_grant_admin_sso[*].arns))
  devai_grant_boundary_arn     = var.devai_grant_operator_permissions_boundary_arn != null ? var.devai_grant_operator_permissions_boundary_arn : one(data.aws_iam_policy.devai_grant_boundary[*].arn)
  devai_grant_email_secret_arn = var.devai_grant_operator_email_hmac_secret_arn != null ? var.devai_grant_operator_email_hmac_secret_arn : one(data.aws_secretsmanager_secret.devai_grant_email_hmac[*].arn)
  devai_grant_aurora_params    = var.devai_grant_aurora_host != "" && var.devai_grant_aurora_database != "" ? { "aurora-host" = var.devai_grant_aurora_host, "aurora-database" = var.devai_grant_aurora_database } : {}

  # Stored in SSM operator-role-arn. Owner-confirmed form: the IAM role ARN (path /, so name only).
  # PR #100 (HEAD 9618d85, commit 9c04c2b) compares the partition, account and role name of the STS caller with this
  # value, so the IAM role ARN form matches an assumed-role session of this role.
  devai_grant_operator_role_arn = "arn:aws:iam::${local.devai_grant_account_id}:role/${local.devai_grant_role_name}"

  # RPL-446: identity-table exists only when the name is set (default null keeps the planned output unchanged).
  devai_grant_identity_table_name = var.devai_grant_operator_identity_table_name
  devai_grant_identity_table_arn  = local.devai_grant_identity_table_name == null ? null : "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.devai_grant_identity_table_name}"

  devai_grant_params = var.devai_grant_operator_enabled ? merge({
    "aws-account-id"       = local.devai_grant_account_id
    "operator-role-arn"    = local.devai_grant_operator_role_arn
    "region"               = var.aws_region
    "account-status-table" = aws_dynamodb_table.account_status.name
    "handoff-table"        = aws_dynamodb_table.identity_handoff.name
  }, local.devai_grant_aurora_params, local.devai_grant_identity_table_name == null ? {} : { "identity-table" = local.devai_grant_identity_table_name }) : {}

  devai_grant_param_arns = concat([for k in concat(["aws-account-id", "operator-role-arn", "region", "account-status-table", "handoff-table"], keys(local.devai_grant_aurora_params)) :
    "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.devai_grant_param_root}/${k}"],
  local.devai_grant_identity_table_name == null ? [] : ["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.devai_grant_param_root}/identity-table"])

  # DynamoDB mode of the CLI. Added only when the identity table name is set, so the default policy output stays unchanged.
  # LeadingKeys keeps every identity action on the row types the CLI uses. The Null check denies a request without the key.
  # A for with a filter (not a conditional) keeps statements of different shapes, with or without Condition.
  devai_grant_identity_statements = [for s in [
    {
      # grant and revoke: audit row. Attributes are the ones DynamoAccountStatusStoreAdapter writes (actor and reason on revoke);
      # its condition expression names pk only.
      Sid      = "IdentityAuditWrite"
      Effect   = "Allow"
      Action   = ["dynamodb:PutItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "action", "at", "actor", "reason"] }
        Null                        = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # grant: revoke-pending marker check only.
      Sid      = "IdentityRevokePendingCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["REVOKE_PENDING#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # revoke: profile row exists, when the account has no access value yet. Key attributes only (attribute_exists(pk)),
      # because the role has no read on ACCT# rows. The Null checks deny a request without a key or without attributes.
      Sid      = "IdentityProfileExistsCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk"] }
        Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
      }
    },
    {
      # revoke: account-status check in the transaction that closes a revoke-pending marker.
      Sid      = "AccountStatusRevokeCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = ["arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${aws_dynamodb_table.account_status.name}"]
    },
    {
      # find-account: the email index row only. The CLI reads the whole item, so there is no dynamodb:Attributes condition.
      Sid      = "IdentityEmailIndexRead"
      Effect   = "Allow"
      Action   = ["dynamodb:GetItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["EMAIL#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # revoke: sets resolvedAt on the revoke-pending marker only.
      Sid      = "IdentityRevokePendingClose"
      Effect   = "Allow"
      Action   = ["dynamodb:UpdateItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["REVOKE_PENDING#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
  ] : s if local.devai_grant_identity_table_name != null]

  # find-account: the key that turns an email into its index key. Exact ARN; the boundary pins the same secret name.
  devai_grant_secret_statements = [for arn in compact([local.devai_grant_email_secret_arn]) : {
    Sid      = "EmailIndexKeyRead"
    Effect   = "Allow"
    Action   = ["secretsmanager:GetSecretValue"]
    Resource = [arn]
  }]

  devai_grant_operator_trust = {
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OwnerSsoRoleAssume"
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = local.devai_grant_trusted_arns }
    }]
  }

  devai_grant_operator_policy = {
    Version = "2012-10-17"
    Statement = concat([
      {
        # TrustedDevTarget.load: GetParameter on the fixed paths that exist. No GetParameters, no path read, no wildcard.
        Sid      = "GrantTargetParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = local.devai_grant_param_arns
      },
      {
        # Grant path: mirror.read (GetItem) and replaceDevAiIfUnchanged (UpdateItem). No PutItem, no Delete, no Query/Scan.
        Sid      = "AccountStatusGetUpdate"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
        Resource = ["arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${aws_dynamodb_table.account_status.name}"]
      },
      {
        # The CLI must never edit its own trusted target. Beats any Allow, including a later boundary or policy change.
        Sid    = "DenyTargetParamWrite"
        Effect = "Deny"
        Action = [
          "ssm:PutParameter", "ssm:DeleteParameter", "ssm:DeleteParameters",
          "ssm:LabelParameterVersion", "ssm:UnlabelParameterVersion",
          "ssm:AddTagsToResource", "ssm:RemoveTagsFromResource",
        ]
        Resource = ["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.devai_grant_param_root}/*"]
      },
      {
        Sid      = "DenyIam"
        Effect   = "Deny"
        Action   = ["iam:*"]
        Resource = ["*"]
      },
      {
        # No role chaining from this role.
        Sid      = "DenyRoleChaining"
        Effect   = "Deny"
        Action   = ["sts:AssumeRole"]
        Resource = ["*"]
      },
      {
        # Any resource whose ARN carries "prod" is out of reach, whatever else is added later.
        Sid      = "DenyProdNamedResources"
        Effect   = "Deny"
        Action   = ["dynamodb:*", "ssm:*", "rds-db:connect"]
        Resource = ["arn:aws:dynamodb:*:*:table/*prod*", "arn:aws:ssm:*:*:parameter/*prod*", "arn:aws:rds-db:*:*:dbuser:*/*prod*", "arn:aws:rds-db:*:*:dbuser:*prod*/*"]
      },
    ], local.devai_grant_identity_statements, local.devai_grant_secret_statements)
  }
}

resource "aws_iam_role" "devai_grant_operator" {
  count                = var.devai_grant_operator_enabled ? 1 : 0
  name                 = local.devai_grant_role_name
  path                 = "/"
  max_session_duration = 3600
  assume_role_policy   = jsonencode(local.devai_grant_operator_trust)
  permissions_boundary = local.devai_grant_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = coalesce(local.devai_grant_boundary_arn, "unset") == "arn:aws:iam::${local.devai_grant_account_id}:policy/dev-boundary/${local.devai_grant_role_name}"
      error_message = "The permissions boundary must be the operator boundary of this DEV account."
    }
    # PI98-M01: only SSO roles of this DEV account may assume the role. The account comes from the caller identity, not a literal.
    precondition {
      condition     = alltrue([for a in local.devai_grant_trusted_arns : try(split(":", a)[4], "") == local.devai_grant_account_id])
      error_message = "Every trusted principal must belong to the same AWS account as the DEV caller identity (no cross-account principal)."
    }
    # Same form as the variable validation, repeated because a looked-up ARN does not pass through it.
    precondition {
      condition     = alltrue([for a in local.devai_grant_trusted_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/aws-reserved/sso\\.amazonaws\\.com/(.+/)?AWSReservedSSO_[A-Za-z0-9_+=,.@-]+$", a)) && !can(regex("[*?]", a))])
      error_message = "Every trusted principal must be one exact SSO role ARN (no wildcard, no root)."
    }
    precondition {
      condition     = length(var.devai_grant_operator_trusted_principal_arns) > 0 || length(local.devai_grant_trusted_arns) == 1
      error_message = "The lookup must find exactly one admin SSO role in this account. With none or several, set devai_grant_operator_trusted_principal_arns."
    }
    precondition {
      condition     = (var.devai_grant_aurora_host == "") == (var.devai_grant_aurora_database == "")
      error_message = "Set devai_grant_aurora_host and devai_grant_aurora_database together, or leave both empty."
    }
    # RPL-446: fail closed. Without the identity table the DynamoDB-mode grant cannot run,
    # so enabling the role without it is refused at plan (no role, no parameter, no half-set policy).
    precondition {
      condition     = !var.devai_grant_operator_enabled || var.devai_grant_operator_identity_table_name != null
      error_message = "devai_grant_operator_identity_table_name is required when devai_grant_operator_enabled is true."
    }
    precondition {
      condition     = can(regex("^arn:aws:secretsmanager:${var.aws_region}:${local.devai_grant_account_id}:secret:ranikun/dev/identity/devai-email-hmac-key-[A-Za-z0-9]{6}$", local.devai_grant_email_secret_arn))
      error_message = "The email HMAC secret must be the exact ranikun/dev/identity/devai-email-hmac-key secret in the DEV region and account."
    }
  }
}

resource "aws_iam_role_policy" "devai_grant_operator" {
  count  = var.devai_grant_operator_enabled ? 1 : 0
  name   = "${local.devai_grant_role_name}-grant"
  role   = aws_iam_role.devai_grant_operator[0].name
  policy = jsonencode(local.devai_grant_operator_policy)
}

# Plain String, no secret. Names are the constants in TrustedDevTarget. Terraform owns the values (DEC-085); the CLI only reads.
resource "aws_ssm_parameter" "devai_grant" {
  for_each = local.devai_grant_params
  name     = "${local.devai_grant_param_root}/${each.key}"
  type     = "String"
  value    = each.value
  tags     = var.tags
}

output "devai_grant_operator_role_arn" {
  description = "ARN of the DEVAI grant operator role, or null while devai_grant_operator_enabled is false."
  value       = one(aws_iam_role.devai_grant_operator[*].arn)
}

output "devai_grant_operator_policy_json" {
  description = "Inline policy and trust of the grant operator role, computed even when off for review. Not secrets."
  value       = { policy = jsonencode(local.devai_grant_operator_policy), trust = jsonencode(local.devai_grant_operator_trust) }
}
