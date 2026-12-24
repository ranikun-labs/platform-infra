variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit DEV account ID."
  }
}
variable "aws_region" {
  type = string
  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$", var.aws_region)) && !startswith(var.aws_region, "us-gov-")
    error_message = "Supply a commercial AWS region."
  }
}
variable "github_oidc_provider_arn" {
  type        = string
  description = "ARN of the existing account-wide GitHub OIDC provider; managed by its separate owner."
  validation {
    condition     = var.github_oidc_provider_arn == "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"
    error_message = "Use the existing GitHub provider in the DEV account."
  }
}
variable "cluster_name" {
  type        = string
  description = "Existing DEV ECS cluster name."
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]*dev[A-Za-z0-9_-]*$", var.cluster_name))
    error_message = "Cluster name must contain dev and use ECS name characters."
  }
}
variable "tags" {
  type    = map(string)
  default = {}
}
variable "name_prefix" {
  type = string
  validation {
    condition     = var.name_prefix == "ranikun-platform-dev"
    error_message = "Use ranikun-platform-dev as the platform prefix."
  }
}

variable "github_oidc_subjects" {
  type        = map(object({ publish = string, deploy = string }))
  description = "Confirmed exact per-environment caller subjects; keys must match this owner's workloads. No fallback to inferred or legacy subjects."
  validation {
    condition     = toset(keys(var.github_oidc_subjects)) == toset(["gateway", "core"])
    error_message = "Supply exact publish/deploy subjects for only: gateway, core."
  }
}

variable "permissions_boundaries" {
  type = map(object({ publish = string, deploy = string }))
  validation {
    condition     = toset(keys(var.permissions_boundaries)) == toset(["gateway", "core"])
    error_message = "Supply reviewed per-workload publisher and deployer boundaries."
  }
}
variable "db_applied_sha_ssm_enabled" {
  description = "Create the core applied-SHA SSM parameter and its GetParameter grant (RPL-636). Off by default: no resource here."
  type        = bool
  default     = false
}
