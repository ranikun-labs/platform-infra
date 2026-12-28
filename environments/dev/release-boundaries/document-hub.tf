# ---- Document hub boundary (RPL-633). Ceiling for the execution role dev-platform-document-hub-exec (document-hub root) ONLY.
# A separate boundary, so the shared dev-platform-lambda ceiling stays unchanged. The names below are fixed in the document-hub and
# identity-lambda roots; change them together.
# Off by default: nothing is created. Once created, turning the switch off fails the plan (prevent_destroy), like the other boundaries.
# Creating this policy is an administrator local apply of this root (Owner Gate). CI never applies this root.

variable "document_hub_boundary_enabled" {
  description = "Create the document hub Lambda permissions boundary (dev-platform-document-hub, RPL-633). Off by default: nothing is created."
  type        = bool
  default     = false
}

locals {
  document_hub_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        # Same item actions as the role policy. No Scan, batch write, index or table administration.
        Sid    = "DocumentHubTableItems"
        Effect = "Allow"
        Action = [
          "dynamodb:BatchGetItem",
          "dynamodb:ConditionCheckItem",
          "dynamodb:DeleteItem",
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:Query",
          "dynamodb:UpdateItem",
        ]
        Resource = ["arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-document-hub"]
      },
      {
        Sid      = "DocumentHubOwnLogGroupWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${local.region}:${local.acct}:log-group:/aws/lambda/dev-platform-document-hub:*"]
      },
      {
        # One alias. The unqualified function and the live alias (login API) stay outside the ceiling.
        Sid      = "IdentityAccountCheckInvoke"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = ["arn:aws:lambda:${local.region}:${local.acct}:function:ranikun-platform-dev-identity:document-hub"]
      },
    ]
  }
}

resource "aws_iam_policy" "document_hub" {
  count  = var.document_hub_boundary_enabled ? 1 : 0
  name   = "dev-platform-document-hub"
  path   = "/dev-boundary/"
  policy = jsonencode(local.document_hub_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

output "document_hub_boundary_arn" {
  description = "ARN of the document hub Lambda permissions boundary (RPL-633). Set as permissions_boundary_arn in environments/dev/document-hub after an administrator applies this root (Owner Gate). Null while the switch is off."
  value       = one(aws_iam_policy.document_hub[*].arn)
}
