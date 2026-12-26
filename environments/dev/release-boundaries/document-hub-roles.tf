# ---- Role ceilings for the document hub (RPL-633, both OFF by default). Administrator local apply only (Owner Gate). CI never applies this root.
#
# 1. MCP resource role (dev-platform-mcp-resource): the shared dev-platform-lambda ceiling, unchanged, plus ONE statement that lets
#    the role invoke the mcp alias of the document hub function. Built from the shared statements, so every shared deny stays as is.
#    The shared ceiling itself is not edited. Other U-10 roles keep using it.
# 2. Account erasure role (dev-platform-document-hub-erasure): a ceiling for the one table only. UpdateItem and DeleteItem are
#    allowed only when the request does not ask for the old item back (dynamodb:ReturnValues absent or NONE). The IfExists form
#    matters: the erasure tool never sends ReturnValues, so an absent key must pass.
#
# Order for the erasure role: create this ceiling, attach it to the role (document_hub_erasure_role_enabled), then BEFORE the role
# writes to any real account, one deletion of a DEV test account must pass with the fixed erasure tool (platform-services PR 194,
# after it is merged). That check is a DEV step, not an AWS fact. The hub call switch has its own order (README).
#
# Switches: nothing is created while a switch is false. Turning a switch off after creation fails the plan (prevent_destroy).

variable "document_hub_mcp_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-mcp-resource (RPL-633): the shared U-10 ceiling plus the document hub mcp alias invoke. Off by default."
  type        = bool
  default     = false
}

variable "document_hub_erasure_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-document-hub-erasure (RPL-633): the document hub table ceiling for the erasure role. Off by default."
  type        = bool
  default     = false
}

locals {
  document_hub_table_arn = "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-document-hub"

  document_hub_mcp_boundary_document = {
    Version = "2012-10-17"
    Statement = concat(local.lambda_boundary_document.Statement, [
      {
        # One alias. Not the bare function and not the web alias (the web alias is called by the API route, not by the MCP role).
        Sid      = "DocumentHubMcpAliasInvoke"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = ["arn:aws:lambda:${local.region}:${local.acct}:function:dev-platform-document-hub:mcp"]
      },
    ])
  }

  document_hub_erasure_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DocumentHubEraseDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = [local.document_hub_table_arn]
      },
      {
        # Same five attributes as the role policy (environments/dev/platform/document-hub-erasure.tf). Select must be SPECIFIC_ATTRIBUTES.
        Sid      = "DocumentHubEraseQuery"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.document_hub_table_arn]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
          StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false", "dynamodb:Select" = "false" }
        }
      },
      {
        # The deleted item is not returned on success. Absent key passes (IfExists), NONE passes, ALL_OLD is not allowed.
        Sid      = "DocumentHubEraseDeleteRowsNoReturn"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem"]
        Resource = [local.document_hub_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "StringEqualsIfExists"    = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        # Closing the usage row. The new values are not returned.
        Sid      = "DocumentHubEraseCloseUsageNoReturn"
        Effect   = "Allow"
        Action   = ["dynamodb:UpdateItem"]
        Resource = [local.document_hub_table_arn]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          "StringEqualsIfExists"    = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
    ]
  }
}

resource "aws_iam_policy" "document_hub_mcp_resource" {
  count  = var.document_hub_mcp_boundary_enabled ? 1 : 0
  name   = "dev-platform-mcp-resource"
  path   = "/dev-boundary/"
  policy = jsonencode(local.document_hub_mcp_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "document_hub_erasure" {
  count  = var.document_hub_erasure_boundary_enabled ? 1 : 0
  name   = "dev-platform-document-hub-erasure"
  path   = "/dev-boundary/"
  policy = jsonencode(local.document_hub_erasure_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

output "mcp_resource_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-mcp-resource (RPL-633). Set as mcp_resource_permissions_boundary_arn in environments/dev/platform after an administrator applies this root (Owner Gate). Null while the switch is off."
  value       = one(aws_iam_policy.document_hub_mcp_resource[*].arn)
}

output "document_hub_erasure_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-document-hub-erasure (RPL-633). Set as document_hub_erasure_permissions_boundary_arn in environments/dev/platform. Null while the switch is off."
  value       = one(aws_iam_policy.document_hub_erasure[*].arn)
}
