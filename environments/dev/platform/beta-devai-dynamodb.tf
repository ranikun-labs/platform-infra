# DevAI MCP Private Beta: DynamoDB table for beta applications, invite tokens, invite sends and signup tickets.
# Default OFF (beta_infra_enabled = false): no table, role, role policy or log group is planned.
# Name follows the platform table scheme <env>-platform-<name>: dev-platform-devai-beta.
# Key scheme: one partition key pk (S), no sort key, no GSI. Item kinds are separated by pk prefix
# (BetaApplication#, BetaInviteToken#, BetaInviteSend#, BetaSignupTicket#); IAM scopes access with dynamodb:LeadingKeys.
# Caps, encryption and deletion protection follow dynamodb-platform.tf: on-demand caps (M-14), AWS-owned key
# (no server_side_encryption block, DEC-117), deletion protection on.
# PITR is on, like oauth-state, and stays on (Owner decision, 2026-12-14). Trade-off: a PITR restore can revive consumed
# one-time invite tokens (the reason identity-handoff turns PITR off). This is NOT accepted unconditionally. After any
# restore, every invite and signup ticket/token must be invalidated, and role and permission assignments must be
# re-reconciled before the feature is re-enabled. These conditions remain in force (see the PITR runbook in README).
# TTL attribute is "ttl". DynamoDB deletes expired rows lazily, so application code must check expiry itself.

variable "beta_infra_enabled" {
  description = "DevAI MCP Private Beta: creates the beta DynamoDB table, four Lambda execution roles, their inline policies and log groups. Default false plans nothing. Enabling needs the Owner Apply gate (see README)."
  type        = bool
  default     = false
}

variable "beta_ses_identity_arn" {
  description = "ARN of the single SES identity the beta operator role may send from. Empty (default) omits the SES statement entirely."
  type        = string
  default     = ""
  validation {
    condition     = var.beta_ses_identity_arn == "" || can(regex("^arn:aws:ses:[a-z0-9-]+:[0-9]{12}:identity/[^*/ ]+$", var.beta_ses_identity_arn))
    error_message = "beta_ses_identity_arn must be empty or one SES identity ARN (arn:aws:ses:<region>:<account>:identity/<domain-or-address>), without wildcards."
  }
}

variable "beta_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-beta-lambda (release-boundaries output beta_lambda_boundary_arn). Required when beta_infra_enabled is true. Not the shared lambda_permissions_boundary_arn."
  type        = string
  default     = null
  validation {
    condition     = var.beta_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-beta-lambda$", var.beta_permissions_boundary_arn))
    error_message = "beta_permissions_boundary_arn must be the dev-platform-beta-lambda boundary ARN under /dev-boundary/."
  }
}

variable "beta_ses_configuration_set_arn" {
  description = "ARN of the SES configuration set the beta operator role may send through. Required with beta_ses_identity_arn (the notify configuration set from ses-notify.tf). Empty omits the SES statement."
  type        = string
  default     = ""
  validation {
    condition     = var.beta_ses_configuration_set_arn == "" || can(regex("^arn:aws:ses:[a-z0-9-]+:[0-9]{12}:configuration-set/[^*/ ]+$", var.beta_ses_configuration_set_arn))
    error_message = "beta_ses_configuration_set_arn must be empty or one SES configuration-set ARN, without wildcards."
  }
  # All three SES inputs are set together or not at all (the from address is validated in its own variable block).
  validation {
    condition = (var.beta_ses_identity_arn == "" && var.beta_ses_configuration_set_arn == "" && var.beta_ses_from_address == "") || (
      var.beta_ses_identity_arn != "" && var.beta_ses_configuration_set_arn != "" && var.beta_ses_from_address != ""
    )
    error_message = "Set all three SES inputs (beta_ses_identity_arn, beta_ses_configuration_set_arn, beta_ses_from_address) or none."
  }
  # Identity and configuration set must be in one account and region, and that must be this DEV root's account and region.
  validation {
    condition = var.beta_ses_configuration_set_arn == "" || var.beta_ses_identity_arn == "" || (
      try(split(":", var.beta_ses_identity_arn)[3], "") == try(split(":", var.beta_ses_configuration_set_arn)[3], "") &&
      try(split(":", var.beta_ses_identity_arn)[4], "") == try(split(":", var.beta_ses_configuration_set_arn)[4], "") &&
      try(split(":", var.beta_ses_identity_arn)[4], "") == var.aws_account_id &&
      try(split(":", var.beta_ses_identity_arn)[3], "") == var.aws_region
    )
    error_message = "The SES identity and configuration set ARNs must share one account and region, equal to this DEV account and aws_region."
  }
}

variable "beta_ses_from_address" {
  description = "Value of the ses:FromAddress condition on the beta operator SES statement. Required when beta_ses_identity_arn is set (checked on the policy resource)."
  type        = string
  default     = ""
  validation {
    condition     = var.beta_ses_from_address == "" || can(regex("^[^@\\s*?]+@[^@\\s*?]+$", var.beta_ses_from_address))
    error_message = "beta_ses_from_address must be empty or one email address without wildcards."
  }
}

locals {
  beta_table_name = "${local.platform_table_env}-platform-devai-beta"
  beta_table_arn  = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.beta_table_name}"

  beta_ses_enabled = var.beta_ses_identity_arn != ""
}

resource "aws_dynamodb_table" "beta_devai" {
  count        = var.beta_infra_enabled ? 1 : 0
  name         = local.beta_table_name
  billing_mode = "PAY_PER_REQUEST"
  on_demand_throughput {
    max_read_request_units  = local.platform_on_demand_max.read
    max_write_request_units = local.platform_on_demand_max.write
  }
  hash_key                    = "pk"
  deletion_protection_enabled = true

  attribute {
    name = "pk"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}
