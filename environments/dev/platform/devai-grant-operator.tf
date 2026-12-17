# RPL-537: CLI-only IAM role for the DEVAI grant operator CLI (platform-services PR #100, dev-ai-grant-cli).
# Goal: the Owner can run `grant --account-id <uuid>` against DEV with a role that holds only what the CLI uses.
# Default OFF (devai_grant_operator_enabled = false): no role, policy, parameter or data source is planned.
#
# Evidence (platform-services PR #100 @ 91a0e8c, TrustedDevTarget / DevAiGrantCommand / DynamoAccountStatusMirrorAdapter):
#   * SSM: the CLI reads exactly seven String parameters under /dev/platform/devai-grant/ (GetParameter, no decryption).
#   * DynamoDB: the grant path calls GetItem (mirror.read) and UpdateItem (replaceDevAiIfUnchanged) on account-status.
#     PutItem exists in the adapters (signup row create, handoff issue) but the grant path never calls it. The handoff
#     table is only wired as a bean; the grant path makes no call to it, so this role gets no handoff table action.
#   * Aurora: IAM database authentication is OFF (live check), so NO rds-db:connect is added.
#   * RPL-537 (Owner approved 2026-12-17): one Secrets Manager read, GetSecretValue on the grant CLI DB secret only
#     (devai_grant_db_secret_arn, created by environments/dev/release/platform devai-grant-db-bootstrap.tf). The DEV admin
#     secret is never referenced here. The CLI (platform-services PR #100) must read this secret before the grant path can
#     use it: that CLI change is a dependency, not part of this file.
#   * STS GetCallerIdentity needs no IAM permission.
# Not in this file: security groups / network reachability to Aurora, the apply, the grant itself.

variable "devai_grant_operator_enabled" {
  description = "RPL-537: creates the DEVAI grant operator role, its inline policy and the seven /dev/platform/devai-grant/* SSM parameters. Default false plans nothing. Enabling needs the Owner Apply gate (README)."
  type        = bool
  default     = false
}

variable "devai_grant_operator_trusted_principal_arns" {
  description = "Owner SSO role ARNs allowed to assume the operator role. Exact ARNs only (AWSReservedSSO_* roles of this DEV account, checked at plan); no wildcard, no root, no user. Required (non-empty) when devai_grant_operator_enabled is true."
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
  description = "ARN of /dev-boundary/dev-platform-devai-grant-operator (release-boundaries output devai_grant_operator_boundary_arn). Required when devai_grant_operator_enabled is true."
  type        = string
  default     = null
  validation {
    condition     = var.devai_grant_operator_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-devai-grant-operator$", var.devai_grant_operator_permissions_boundary_arn))
    error_message = "devai_grant_operator_permissions_boundary_arn must be the dev-platform-devai-grant-operator boundary ARN under /dev-boundary/."
  }
}

variable "devai_grant_db_secret_arn" {
  description = "RPL-537: exact ARN of the grant CLI DB secret ranikun/dev/devai-grant/db-cli (output devai_grant_db_secret_arn of release/platform). Required when devai_grant_operator_enabled is true. Never the DEV admin secret."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_grant_db_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:ranikun/dev/devai-grant/db-cli-[A-Za-z0-9]{6}$", var.devai_grant_db_secret_arn))
    error_message = "devai_grant_db_secret_arn must be the full ARN of ranikun/dev/devai-grant/db-cli (with its 6-character suffix). Not the admin secret, not a wildcard."
  }
}

variable "devai_grant_aurora_host" {
  description = "Writer endpoint of the DEV Aurora cluster (shared root output database_endpoint). Stored in SSM aurora-host. Required when devai_grant_operator_enabled is true. The cluster lives in another root, so it is passed in, not duplicated."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_grant_aurora_host == "" || can(regex("^[A-Za-z0-9.-]+$", var.devai_grant_aurora_host))
    error_message = "devai_grant_aurora_host must be a plain host name (no scheme, port or path)."
  }
}

variable "devai_grant_aurora_database" {
  description = "Aurora database name the CLI connects to (shared root database_name). Stored in SSM aurora-database. Required when devai_grant_operator_enabled is true."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_grant_aurora_database == "" || can(regex("^[A-Za-z0-9_-]+$", var.devai_grant_aurora_database))
    error_message = "devai_grant_aurora_database must match [A-Za-z0-9_-]+ (the CLI URL pattern)."
  }
}

data "aws_caller_identity" "devai_grant" {
  count = var.devai_grant_operator_enabled ? 1 : 0
}

locals {
  devai_grant_role_name  = "${local.platform_table_env}-platform-devai-grant-operator"
  devai_grant_param_root = "/${local.platform_table_env}/platform/devai-grant"
  devai_grant_account_id = try(data.aws_caller_identity.devai_grant[0].account_id, "")

  # Stored in SSM operator-role-arn. Owner-confirmed form: the IAM role ARN (path /, so name only).
  # PR #100 (HEAD 9618d85, commit 9c04c2b) compares the partition, account and role name of the STS caller with this
  # value, so the IAM role ARN form matches an assumed-role session of this role.
  devai_grant_operator_role_arn = "arn:aws:iam::${local.devai_grant_account_id}:role/${local.devai_grant_role_name}"

  devai_grant_params = var.devai_grant_operator_enabled ? {
    "aws-account-id"       = local.devai_grant_account_id
    "operator-role-arn"    = local.devai_grant_operator_role_arn
    "region"               = var.aws_region
    "aurora-host"          = var.devai_grant_aurora_host
    "aurora-database"      = var.devai_grant_aurora_database
    "account-status-table" = aws_dynamodb_table.account_status.name
    "handoff-table"        = aws_dynamodb_table.identity_handoff.name
  } : {}

  devai_grant_param_arns = [for k in ["aws-account-id", "operator-role-arn", "region", "aurora-host", "aurora-database", "account-status-table", "handoff-table"] :
  "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.devai_grant_param_root}/${k}"]

  devai_grant_operator_trust = {
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OwnerSsoRoleAssume"
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = var.devai_grant_operator_trusted_principal_arns }
    }]
  }

  devai_grant_operator_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        # TrustedDevTarget.load: GetParameter on the seven fixed paths. No GetParameters, no path read, no wildcard.
        Sid      = "GrantTargetParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = local.devai_grant_param_arns
      },
      {
        # RPL-537: the grant CLI DB credential only (one ARN). The DEV admin secret is not in this policy.
        Sid      = "GrantDbSecretRead"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = compact([var.devai_grant_db_secret_arn])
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
        # RPL-537: the operator (SSO) path never starts the DB bootstrap task (shared-db-admin injected there only).
        # Explicit Deny so a later Allow or boundary edit cannot open it. Normal CLI RunTask is a separate PR.
        Sid      = "DenyBootstrapTaskLaunch"
        Effect   = "Deny"
        Action   = ["ecs:RunTask", "ecs:StartTask", "ecs:ExecuteCommand", "iam:PassRole"]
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
        Action   = ["dynamodb:*", "ssm:*", "rds-db:connect", "secretsmanager:*"]
        Resource = ["arn:aws:dynamodb:*:*:table/*prod*", "arn:aws:ssm:*:*:parameter/*prod*", "arn:aws:rds-db:*:*:dbuser:*/*prod*", "arn:aws:rds-db:*:*:dbuser:*prod*/*", "arn:aws:secretsmanager:*:*:secret:*prod*"]
      },
    ]
  }
}

resource "aws_iam_role" "devai_grant_operator" {
  count                = var.devai_grant_operator_enabled ? 1 : 0
  name                 = local.devai_grant_role_name
  path                 = "/"
  max_session_duration = 3600
  assume_role_policy   = jsonencode(local.devai_grant_operator_trust)
  permissions_boundary = var.devai_grant_operator_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.devai_grant_operator_permissions_boundary_arn != null
      error_message = "devai_grant_operator_permissions_boundary_arn is required when devai_grant_operator_enabled is true."
    }
    # PI98-M01: only SSO roles of this DEV account may assume the role. The account comes from the caller identity, not a literal.
    precondition {
      condition     = alltrue([for a in var.devai_grant_operator_trusted_principal_arns : try(split(":", a)[4], "") == local.devai_grant_account_id])
      error_message = "Every devai_grant_operator_trusted_principal_arns entry must belong to the same AWS account as the DEV caller identity (no cross-account principal)."
    }
    precondition {
      condition     = length(var.devai_grant_operator_trusted_principal_arns) > 0
      error_message = "devai_grant_operator_trusted_principal_arns needs at least one Owner SSO role ARN when devai_grant_operator_enabled is true."
    }
    precondition {
      condition     = var.devai_grant_aurora_host != "" && var.devai_grant_aurora_database != ""
      error_message = "devai_grant_aurora_host and devai_grant_aurora_database are required when devai_grant_operator_enabled is true."
    }
    precondition {
      condition     = var.devai_grant_db_secret_arn != "" && can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:${local.devai_grant_account_id}:secret:ranikun/dev/devai-grant/db-cli-", var.devai_grant_db_secret_arn))
      error_message = "devai_grant_db_secret_arn is required when devai_grant_operator_enabled is true and must belong to the DEV account."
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
