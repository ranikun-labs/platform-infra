# ---- Document hub restore boundary (RPL-633). Ceiling for the restore role dev-platform-document-hub-restore (platform root) ONLY.
# Off by default: nothing is created. Once created, turning the switch off fails the plan (prevent_destroy), like the other boundaries.
# Creating this policy is an administrator local apply of this root (Owner Gate). CI never applies this root.
#
# The statements below must stay identical to the role policy in environments/dev/platform/document-hub-restore.tf. Change both
# together. The restored table name must be the same value in both roots (document_hub_restore_table_name).

variable "document_hub_restore_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-document-hub-restore (RPL-633). Off by default: nothing is created."
  type        = bool
  default     = false
}

variable "document_hub_restore_table_name" {
  description = "Exact name of the restored document hub table. The same value as document_hub_restore_table_name in environments/dev/platform. Required when the switch is on. Must differ from the live table name."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_restore_table_name == null || can(regex("^dev-platform-document-hub-restored-[a-z0-9-]{1,40}$", var.document_hub_restore_table_name))
    error_message = "document_hub_restore_table_name must be dev-platform-document-hub-restored- followed by 1-40 lowercase letters, digits or hyphens. Other tables (live, status, identity, handoff, oauth) are refused by this format."
  }
}

locals {
  document_hub_restore_live_arn     = "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-document-hub"
  document_hub_restore_status_arn   = "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-account-status"
  document_hub_restore_restored_arn = var.document_hub_restore_table_name == null ? "" : "arn:aws:dynamodb:${local.region}:${local.acct}:table/${var.document_hub_restore_table_name}"

  document_hub_restore_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "LiveDocumentHubDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive"]
        Resource = [local.document_hub_restore_live_arn]
      },
      {
        Sid      = "LiveDocumentHubScanMarks"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_restore_live_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive", "dynamodb:DescribeContinuousBackups"]
        Resource = [local.document_hub_restore_restored_arn]
      },
      {
        Sid      = "RestoredDocumentHubScanDigest"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "version", "contentVersion", "status"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubQueryAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status", "sizeBytes", "categoryId", "documentCount", "usedBytes", "categoryCount", "version"] }
          StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubGetAccountRow"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "status", "sizeBytes", "categoryId", "version"] }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubWriteAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubDeleteAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        Sid      = "RestoredDocumentHubConditionCheckAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:ConditionCheckItem"]
        Resource = [local.document_hub_restore_restored_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        Sid      = "AccountStatusReadAndCheck"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
        Resource = [local.document_hub_restore_status_arn]
      },
      {
        Sid      = "ToolConnectSsmParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = ["arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/aws-account-id", "arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/region", "arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/identity-table", "arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/account-status-table", "arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/handoff-table"]
      },
    ]
  }
}

resource "aws_iam_policy" "document_hub_restore" {
  count  = var.document_hub_restore_boundary_enabled ? 1 : 0
  name   = "dev-platform-document-hub-restore"
  path   = "/dev-boundary/"
  policy = jsonencode(local.document_hub_restore_boundary_document)

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = var.document_hub_restore_table_name != null
      error_message = "document_hub_restore_table_name is required: the boundary names one exact restored table."
    }
    precondition {
      condition     = var.document_hub_restore_table_name != "dev-platform-document-hub" && var.document_hub_restore_table_name != "dev-platform-account-status"
      error_message = "The restored table name must not be the live document hub table or the account status table."
    }
  }
}

output "document_hub_restore_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-document-hub-restore (RPL-633). Set as document_hub_restore_permissions_boundary_arn in environments/dev/platform after an administrator applies this root (Owner Gate). Null while the switch is off."
  value       = one(aws_iam_policy.document_hub_restore[*].arn)
}
