# Document hub restore role (RPL-633). Off by default: nothing is created.
#
# Used only after an administrator restores the document hub table from a point-in-time backup under a NEW table name (PITR does
# not overwrite the live table). This role runs the re-delete tool (platform-services scripts/dev_ai_account_restore_redelete.py)
# against that restored table, before the restored table is connected to the service.
#
# Permissions are the calls that tool makes (file:line list in docs/runbooks/dev-document-hub-apply-and-restore.md section 4):
#   - restored table: Query, GetItem, Scan (digest), and PutItem, UpdateItem, DeleteItem on account rows only;
#   - live table: DescribeTable, DescribeTimeToLive and a read-only Scan;
#   - account status table: GetItem and ConditionCheckItem only;
#   - the five SSM parameters the tool reads at connect time: exact ARNs, ssm:GetParameter only (no path read, no write, no decryption).
# The tool's transactional writes are not granted as a separate action: IAM judges each write in a transaction by its per-item action
# above, so no TransactWriteItems statement is needed (and none is added).
#
# Not here, on purpose: creating, deleting or restoring tables (PITR is an administrator action in the runbook), IAM, Lambda, any
# write to the live table or the status table, and STS (GetCallerIdentity needs no permission). The erasure role is not changed here,
# and it does not read the SSM parameters either.

# Who may assume the role is an Owner decision (no default). The permissions boundary is created by the administrator path
# (release-boundaries root, document-hub-restore-boundary.tf), never here.

variable "document_hub_restore_role_enabled" {
  description = "Create the document hub restore role (RPL-633). Off by default. Needs the trusted role ARN, the boundary ARN and the restored table name."
  type        = bool
  default     = false
}

# Null means "not decided". A variable without any default would fail every plan of this root, also while the switch is off.
variable "document_hub_restore_trusted_role_arn" {
  description = "The one IAM role of this DEV account that may assume the restore role. Owner decision, required when the switch is on. Exact role ARN: no wildcard, root, user or service. Keep the real value in the private tfvars."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_restore_trusted_role_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", var.document_hub_restore_trusted_role_arn))
    error_message = "document_hub_restore_trusted_role_arn must be one exact IAM role ARN (no wildcard, root, user or service)."
  }
}

variable "document_hub_restore_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-document-hub-restore. Required when the switch is on."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_restore_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-document-hub-restore$", var.document_hub_restore_permissions_boundary_arn))
    error_message = "document_hub_restore_permissions_boundary_arn must be the dev-platform-document-hub-restore boundary ARN under /dev-boundary/."
  }
}

# The exact name of the restored table (the point-in-time restore target). One name, no wildcard, and a fixed format: the prefix
# dev-platform-document-hub-restored- plus 1-40 lowercase letters, digits or hyphens. The format keeps the role away from the live,
# status, identity, handoff and oauth tables. The role precondition repeats the live and status refusal.
variable "document_hub_restore_table_name" {
  description = "Exact name of the restored document hub table (one name, no wildcard). Required when the switch is on. Must differ from the live table name. Owner decision."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_restore_table_name == null || can(regex("^dev-platform-document-hub-restored-[a-z0-9-]{1,40}$", var.document_hub_restore_table_name))
    error_message = "document_hub_restore_table_name must be dev-platform-document-hub-restored- followed by 1-40 lowercase letters, digits or hyphens. Other tables (live, status, identity, handoff, oauth) are refused by this format."
  }
}

locals {
  document_hub_restore_on = var.document_hub_restore_role_enabled ? 1 : 0

  # Same naming convention as the other roots: "dev" + "-platform-...". The live table and the status table are fixed names.
  document_hub_live_table_arn     = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.platform_table_env}-platform-document-hub"
  document_hub_status_table_arn   = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.platform_table_env}-platform-account-status"
  document_hub_restored_table_arn = var.document_hub_restore_table_name == null ? "" : "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${var.document_hub_restore_table_name}"

  document_hub_restore_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        # Live table, read only. The tool checks it exists and that its TTL is DISABLED (describe_table, describe_time_to_live).
        Sid      = "LiveDocumentHubDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive"]
        Resource = [local.document_hub_live_table_arn]
      },
      {
        # read_marks: a strongly consistent full Scan of the live table. The attribute list also covers the closed-account check on the live table (pk, sk, status).
        Sid      = "LiveDocumentHubScanMarks"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_live_table_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        # Restored table: the restore summary, PITR and TTL checks, and the state after the run.
        Sid      = "RestoredDocumentHubDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive", "dynamodb:DescribeContinuousBackups"]
        Resource = [local.document_hub_restored_table_arn]
      },
      {
        # digest(): before and after the run, a full Scan that projects five attributes. The list also covers the closed-account check on the restored table (pk, sk, status). Titles and bodies are not projected.
        Sid      = "RestoredDocumentHubScanDigest"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "version", "contentVersion", "status"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        # read_document_hub (ACCT# and RL# partitions), delete_hub_row fallback, recount. The attribute list is the union of their
        # projections. Select: read_document_hub sends SPECIFIC_ATTRIBUTES, but recount and the scans send no Select. The condition is therefore IfExists (absent passes, ALL_ATTRIBUTES is refused). UNKNOWN: AWS evaluation of an absent Select with a ProjectionExpression.
        Sid      = "RestoredDocumentHubQueryAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status", "sizeBytes", "categoryId", "documentCount", "usedBytes", "categoryCount", "version"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
        }
      },
      {
        # get(): account rows by exact key (DOC#, BODY#, CAT#, USAGE, DEL#). Reads only pk, status, sizeBytes, categoryId, version.
        Sid      = "RestoredDocumentHubGetAccountRow"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "status", "sizeBytes", "categoryId", "version"] }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
        }
      },
      {
        # Put: a deleted-mark row (DEL#). Update: the usage and category counters, and the closed usage row. Account partitions only.
        Sid      = "RestoredDocumentHubWriteAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        # Delete: document, body and account rows (ACCT#) and the request-count rows of the RL# partitions. No old item returned.
        Sid      = "RestoredDocumentHubDeleteAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        # mark_only_items (document already gone): ConditionCheckItem on the USAGE and DOC# keys, in one transaction with the mark.
        Sid      = "RestoredDocumentHubConditionCheckAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:ConditionCheckItem"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        # read_status (GetItem) and the status check inside close_document_hub (ConditionCheckItem). No write action on this table.
        Sid      = "AccountStatusReadAndCheck"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
        Resource = [local.document_hub_status_table_arn]
      },
      {
        Sid      = "ToolConnectSsmParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = ["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/aws-account-id", "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/region", "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/identity-table", "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/account-status-table", "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/handoff-table"]
      },
    ]
  }
}

resource "aws_iam_role" "document_hub_restore" {
  count                = local.document_hub_restore_on
  name                 = "${local.platform_table_env}-platform-document-hub-restore"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "ApprovedRoleOnly"
      Effect    = "Allow"
      Principal = { AWS = [var.document_hub_restore_trusted_role_arn] }
      Action    = "sts:AssumeRole"
    }]
  })
  permissions_boundary = var.document_hub_restore_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.document_hub_restore_trusted_role_arn != null
      error_message = "document_hub_restore_trusted_role_arn is an Owner decision with no default. Set it before enabling the restore role."
    }
    precondition {
      condition     = var.document_hub_restore_permissions_boundary_arn != null
      error_message = "document_hub_restore_permissions_boundary_arn is required for the restore role."
    }
    precondition {
      condition     = var.document_hub_restore_table_name != null
      error_message = "document_hub_restore_table_name is required: the restore role works on one exact restored table."
    }
    precondition {
      condition     = var.document_hub_restore_table_name != "${local.platform_table_env}-platform-document-hub" && var.document_hub_restore_table_name != "${local.platform_table_env}-platform-account-status"
      error_message = "The restored table name must not be the live document hub table or the account status table."
    }
    precondition {
      condition     = alltrue([for arn in [var.document_hub_restore_trusted_role_arn, var.document_hub_restore_permissions_boundary_arn] : arn == null ? true : split(":", arn)[4] == var.aws_account_id])
      error_message = "The trusted role and the boundary must belong to this DEV account."
    }
  }
}

resource "aws_iam_role_policy" "document_hub_restore" {
  count  = local.document_hub_restore_on
  name   = "document-hub-restore"
  role   = aws_iam_role.document_hub_restore[0].name
  policy = jsonencode(local.document_hub_restore_policy)

  lifecycle {
    precondition {
      condition     = var.document_hub_restore_table_name != null
      error_message = "document_hub_restore_table_name is required before the restore policy can name the restored table."
    }
  }
}

output "document_hub_restore_role_arn" {
  description = "ARN of the document hub restore role. Null while the switch is off."
  value       = one(aws_iam_role.document_hub_restore[*].arn)
}
