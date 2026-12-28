# Document hub erasure role (RPL-633). Off by default: nothing is created.
#
# Holds only the document hub part of the account erasure tool (platform-services scripts/dev_ai_account_erasure.py @ ac623ce6,
# docs/runbooks/dev-ai-account-erasure.md section 7): one table, no index, no other table. The tool also uses the Identity,
# account-status, handoff and oauth-state tables and SSM parameters; those permissions are NOT here, so this role alone does not run it.
#
# Who may assume the role is an Owner decision: the trusted principal has no usable default, and turning the switch on without it
# fails the plan. The permissions boundary is created by the administrator path (release-boundaries), never here.

variable "document_hub_erasure_role_enabled" {
  description = "Create the document hub erasure role (RPL-633). Off by default. Needs document_hub_erasure_trusted_role_arn and document_hub_erasure_permissions_boundary_arn."
  type        = bool
  default     = false
}

# Null means "not decided". A variable without any default would fail every plan of this root, also while the switch is off.
variable "document_hub_erasure_trusted_role_arn" {
  description = "The one IAM role of this DEV account that may assume the erasure role. Owner decision, required when the switch is on. Exact role ARN: no wildcard, root, user or service. Keep the real value in the private tfvars."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_erasure_trusted_role_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", var.document_hub_erasure_trusted_role_arn))
    error_message = "document_hub_erasure_trusted_role_arn must be one exact IAM role ARN (no wildcard, root, user or service)."
  }
}

variable "document_hub_erasure_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-document-hub-erasure. Required when the switch is on."
  type        = string
  default     = null
  validation {
    condition     = var.document_hub_erasure_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-document-hub-erasure$", var.document_hub_erasure_permissions_boundary_arn))
    error_message = "document_hub_erasure_permissions_boundary_arn must be the dev-platform-document-hub-erasure boundary ARN under /dev-boundary/."
  }
}

locals {
  document_hub_erasure_on    = var.document_hub_erasure_role_enabled ? 1 : 0
  document_hub_erasure_table = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.platform_table_env}-platform-document-hub"

  document_hub_erasure_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        # The tool checks whether the table exists before every command. The action has no key condition.
        Sid      = "DocumentHubDescribeTable"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = [local.document_hub_erasure_table]
      },
      {
        # The five attributes of read_document_hub in the tool: pk is also its key condition, pk and sk its paging key.
        # Select has no IfExists and every key has a Null guard, so a request without them is refused. The caller must therefore
        # send Select = SPECIFIC_ATTRIBUTES together with its ProjectionExpression.
        Sid      = "DocumentHubQueryAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.document_hub_erasure_table]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
          StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false", "dynamodb:Select" = "false" }
        }
      },
      {
        # Null guard: an absent LeadingKeys key would make ForAllValues true.
        Sid      = "DocumentHubDeleteAccountRows"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem"]
        Resource = [local.document_hub_erasure_table]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        # Closing the usage row, which stops new writes before the rows are deleted.
        Sid      = "DocumentHubCloseAccount"
        Effect   = "Allow"
        Action   = ["dynamodb:UpdateItem"]
        Resource = [local.document_hub_erasure_table]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
    ]
  }
}

resource "aws_iam_role" "document_hub_erasure" {
  count                = local.document_hub_erasure_on
  name                 = "${local.platform_table_env}-platform-document-hub-erasure"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "ApprovedRoleOnly"
      Effect    = "Allow"
      Principal = { AWS = [var.document_hub_erasure_trusted_role_arn] }
      Action    = "sts:AssumeRole"
    }]
  })
  permissions_boundary = var.document_hub_erasure_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.document_hub_erasure_trusted_role_arn != null
      error_message = "document_hub_erasure_trusted_role_arn is an Owner decision with no default. Set it before enabling the erasure role."
    }
    precondition {
      condition     = var.document_hub_erasure_permissions_boundary_arn != null
      error_message = "document_hub_erasure_permissions_boundary_arn is required for the erasure role."
    }
    precondition {
      condition     = alltrue([for arn in [var.document_hub_erasure_trusted_role_arn, var.document_hub_erasure_permissions_boundary_arn] : arn == null ? true : split(":", arn)[4] == var.aws_account_id])
      error_message = "The trusted role and the boundary must belong to this DEV account."
    }
  }
}

resource "aws_iam_role_policy" "document_hub_erasure" {
  count  = local.document_hub_erasure_on
  name   = "document-hub-erasure"
  role   = aws_iam_role.document_hub_erasure[0].name
  policy = jsonencode(local.document_hub_erasure_policy)
}

output "document_hub_erasure_role_arn" {
  description = "ARN of the document hub erasure role. Null while the switch is off."
  value       = one(aws_iam_role.document_hub_erasure[*].arn)
}
