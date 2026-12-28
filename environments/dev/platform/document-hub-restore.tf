# Document hub restore role (RPL-633). Off by default: nothing is created.
#
# Used only after an administrator restores the document hub table from a point-in-time backup under a NEW table name (PITR does
# not overwrite the live table). This role runs the re-delete tool (platform-services scripts/dev_ai_account_restore_redelete.py)
# against that restored table, before the restored table is connected to the service.
#
# Permissions are exactly the DynamoDB calls that tool makes (file:line list in docs/runbooks/dev-document-hub-apply-and-restore.md
# section 4). Restored table: read, write of account rows only. Live table: DescribeTable, DescribeTimeToLive and a read-only Scan.
# Account status table: GetItem and ConditionCheckItem only, plus the TransactWriteItems envelope (writes need a per-item action it
# does not have).
#
# Not here, on purpose: creating, deleting or restoring tables (PITR is an administrator action in the runbook), IAM, Lambda, any
# write to the live table or the status table, and the STS and SSM calls the tool makes at connect time. Like the erasure role, this
# role alone does not run the tool.
#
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

# The exact name of the restored table (the point-in-time restore target). Not a pattern: one name, no wildcard. The live name is
# refused here for the same value and again in the role precondition (the live name is not a variable, so validation cannot see it).
variable "document_hub_restore_table_name" {
  description = "Exact name of the restored document hub table (one name, no wildcard). Required when the switch is on. Must differ from the live table name. Owner decision."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_restore_table_name == null || (can(regex("^[A-Za-z0-9_.-]{3,255}$", var.document_hub_restore_table_name)) && var.document_hub_restore_table_name != "dev-platform-document-hub")
    error_message = "document_hub_restore_table_name must be one exact DynamoDB table name (3-255 letters, digits, _ . -) and must not be the live table name."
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
        # read_marks: a strongly consistent full Scan of the live table that projects four attributes (the deleted-mark rows).
        Sid      = "LiveDocumentHubScanMarks"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_live_table_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion"] }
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
        # digest(): before and after the run, a full Scan that projects five attributes. Titles and bodies are not projected.
        Sid      = "RestoredDocumentHubScanDigest"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "version", "contentVersion"] }
          Null                        = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        # read_document_hub (ACCT# and RL# partitions), delete_hub_row fallback, recount. The attribute list is the union of their
        # projections. recount sends no Select, so Select is not a condition here.
        Sid      = "RestoredDocumentHubQueryAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status", "sizeBytes", "categoryId", "documentCount", "usedBytes", "categoryCount"] }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
        }
      },
      {
        # get(): account rows by exact key (DOC#, BODY#, CAT#, USAGE, DEL#). No projection, so no attribute condition.
        Sid      = "RestoredDocumentHubGetAccountRow"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = [local.document_hub_restored_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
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
        # The tool sends its writes as transactions (close, counters, one document with its body and mark). The per-item actions above
        # still decide each write. The envelope needs no key condition.
        Sid      = "DocumentHubTransactionEnvelope"
        Effect   = "Allow"
        Action   = ["dynamodb:TransactWriteItems"]
        Resource = [local.document_hub_restored_table_arn, local.document_hub_status_table_arn]
      },
      {
        # read_status (GetItem) and the status check inside close_document_hub (ConditionCheckItem). No write action on this table.
        Sid      = "AccountStatusReadAndCheck"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
        Resource = [local.document_hub_status_table_arn]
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
