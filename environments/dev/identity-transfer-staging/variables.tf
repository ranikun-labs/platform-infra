variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]+$", var.aws_region))
    error_message = "Supply a commercial AWS region (ap-northeast-2 for DEV)."
  }
}

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "identity_transfer_staging_enabled" {
  description = "Create the rehearsal tables and roles (RPL-565). Off by default: with false this root plans nothing. Also needs rehearsal_number, operator_role_arn and permissions_boundary_arn."
  type        = bool
  default     = false
}

variable "rehearsal_number" {
  description = "Rehearsal number, 1 to 4 digits. Names are built from it only (dev-identity-stg-<n>-*). There is no name input."
  type        = string
  default     = null
  validation {
    condition     = var.rehearsal_number == null || can(regex("^[0-9]{1,4}$", var.rehearsal_number))
    error_message = "rehearsal_number must be 1 to 4 digits."
  }
}

variable "operator_role_arn" {
  description = "The one exact IAM role ARN allowed to assume both rehearsal roles (the Owner administrator SSO role). No wildcard, account root, user, OIDC or federated principal. Max session 1 hour."
  type        = string
  default     = null
  validation {
    condition = var.operator_role_arn == null || (
      # The character class has no * or ?, so wildcards fail the regex. Only role ARNs match.
      can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$", var.operator_role_arn))
    )
    error_message = "operator_role_arn must be one exact IAM role ARN (arn:aws:iam::<12 digits>:role/...). Wildcards, account roots, users, OIDC and federated principals are rejected."
  }
}

variable "permissions_boundary_arn" {
  description = "ARN of the dev-identity-stg-transfer boundary created by environments/dev/release-boundaries. Required: when null, this root creates nothing (the roles must have a boundary)."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-identity-stg-transfer$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be the dev-identity-stg-transfer policy under /dev-boundary/."
  }
}

variable "tags" {
  description = "Default tags. Rehearsal is added per resource from rehearsal_number."
  type        = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "identity-transfer-staging"
    DataClass   = "synthetic"
    Ticket      = "RPL-565"
  }
}
