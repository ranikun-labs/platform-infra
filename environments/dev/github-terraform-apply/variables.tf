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

variable "github_subject" {
  description = "OIDC subject allowed to assume the apply role. Only the protected dev-infra-apply environment."
  type        = string
  default     = "repo:ranikun-labs/platform-infra:environment:dev-infra-apply"
  validation {
    condition     = var.github_subject == "repo:ranikun-labs/platform-infra:environment:dev-infra-apply"
    error_message = "The apply role may only trust the dev-infra-apply environment of ranikun-labs/platform-infra."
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

variable "iam_permissions_boundary_arns" {
  description = "Existing permissions boundary policy ARNs that roles created for DEV ECS services must carry (the platform preserve variables). Required: an empty list would make every platform IAM role create fail closed."
  type        = list(string)
  validation {
    condition     = length(var.iam_permissions_boundary_arns) >= 1 && alltrue([for a in var.iam_permissions_boundary_arns : can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", a))])
    error_message = "Supply at least one IAM policy ARN for the permissions boundaries."
  }
}
