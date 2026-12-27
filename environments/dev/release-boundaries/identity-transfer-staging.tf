# ---- Identity transfer rehearsal boundary (RPL-565). Ceiling for the two rehearsal roles in
# environments/dev/identity-transfer-staging (transfer-load, transfer-rollback). Staging tables only.
# Off by default: nothing is created. Once created, turning the switch off fails the plan (prevent_destroy), like the other boundaries.
# Creating this policy is an administrator local apply of this root (Owner Gate). CI never applies this root.
# A ceiling grants nothing by itself. The real permissions are the narrower role policies in identity-transfer-staging.
# The name below is fixed in identity-transfer-staging; change them together.

variable "identity_transfer_staging_boundary_enabled" {
  description = "Create the identity transfer rehearsal permissions boundary (dev-identity-stg-transfer, RPL-565). Off by default: nothing is created."
  type        = bool
  default     = false
}

locals {
  identity_transfer_staging_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        # Rehearsal tables only: dev-identity-stg-<n>-identity, -account-status, -transfer-run. The numbered role policies narrow this further.
        Sid    = "IdentityTransferStagingItems"
        Effect = "Allow"
        Action = [
          "dynamodb:ConditionCheckItem",
          "dynamodb:DeleteItem",
          "dynamodb:DescribeTable",
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:Query",
          "dynamodb:Scan",
          "dynamodb:UpdateItem",
        ]
        Resource = ["arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-identity-stg-*"]
      },
      {
        # Operating tables: no action at all, even if a role policy is widened later.
        Sid      = "IdentityTransferDenyOperatingTables"
        Effect   = "Deny"
        Action   = ["dynamodb:*"]
        Resource = ["arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-*"]
      },
      {
        Sid      = "IdentityTransferDenyPermissionChanges"
        Effect   = "Deny"
        Action   = ["iam:*", "sts:AssumeRole", "sts:AssumeRole*"]
        Resource = ["*"]
      },
    ]
  }
}

resource "aws_iam_policy" "identity_transfer_staging" {
  count  = var.identity_transfer_staging_boundary_enabled ? 1 : 0
  name   = "dev-identity-stg-transfer"
  path   = "/dev-boundary/"
  policy = jsonencode(local.identity_transfer_staging_boundary_document)
  lifecycle {
    prevent_destroy = true
  }
}

output "identity_transfer_staging_boundary_arn" {
  description = "ARN of the identity transfer rehearsal boundary (RPL-565). Set as permissions_boundary_arn in environments/dev/identity-transfer-staging after an administrator applies this root (Owner Gate). Null while the switch is off."
  value       = one(aws_iam_policy.identity_transfer_staging[*].arn)
}
