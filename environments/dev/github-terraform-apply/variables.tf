# One-time administrator bootstrap. Never applied by CI. See README.md.

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  description = "12-digit DEV account ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "github_oidc_provider_arn" {
  description = "The account's existing GitHub OIDC provider. Must match exactly."
  type        = string
  validation {
    condition     = var.github_oidc_provider_arn == "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"
    error_message = "github_oidc_provider_arn must be the account's token.actions.githubusercontent.com provider."
  }
}

# Immutable IDs for the ID-bearing OIDC subject. Observed repository metadata (owner 211108135, repository 1416285118),
# matching the shared-plan token recorded in environments/dev/release/README.md. Input only so a fork or rename fails
# validation instead of silently widening trust.
variable "github_repository_owner_id" {
  description = "Observed immutable GitHub owner ID of ranikun-labs."
  type        = string
  default     = "211108135"
  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_owner_id))
    error_message = "Supply the observed numeric GitHub repository owner ID."
  }
}

variable "github_repository_id" {
  description = "Observed immutable GitHub repository ID of ranikun-labs/platform-infra."
  type        = string
  default     = "1416285118"
  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "Supply the observed numeric GitHub repository ID."
  }
}

variable "apply_role_name" {
  type    = string
  default = "ranikun-dev-terraform-apply"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.apply_role_name))
    error_message = "apply_role_name must start with ranikun-dev-."
  }
}

variable "pr_plan_role_name" {
  type    = string
  default = "ranikun-dev-terraform-pr-plan"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.pr_plan_role_name))
    error_message = "pr_plan_role_name must start with ranikun-dev-."
  }
}

variable "push_plan_role_name" {
  type    = string
  default = "ranikun-dev-terraform-push-plan"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.push_plan_role_name))
    error_message = "push_plan_role_name must start with ranikun-dev-."
  }
}

variable "manage_plan_prefix_lifecycle" {
  description = "Manage the state bucket's lifecycle configuration in this root. Off by default. Enabling it REPLACES the bucket's whole lifecycle configuration: check existing rules first (README)."
  type        = bool
  default     = false
}
