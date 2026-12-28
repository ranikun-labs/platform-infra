variable "aws_region" { type = string }

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "cluster_arn" {
  description = "The DEV shared ECS cluster (dev-shared). Service ARNs are derived from it; the wake policy names exact services only."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:ecs:[a-z0-9-]+:[0-9]{12}:cluster/dev-shared$", var.cluster_arn))
    error_message = "cluster_arn must be the dev-shared ECS cluster ARN."
  }
}

variable "ecs_wake_enabled" {
  description = "Create the wake Lambda, its URL, role and secret. Off by default: with false this root plans nothing."
  type        = bool
  default     = false
}

variable "permissions_boundary_arn" {
  description = "Optional exact dev-boundary policy ARN for the wake role. Null (default) attaches no boundary; the role still carries only the inline policy scoped to the four service ARNs, the one secret and the one log group. When set, it must be an exact policy/dev-boundary/<name> ARN created by the administrator path."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}

variable "hmac_secret_source" {
  description = "Which store holds the wake HMAC key: secretsmanager (default, current behavior) or ssm (SSM Parameter Store SecureString at the fixed wake path, see main.tf). The handler reads only the selected store and never falls back. Owner switches this after verifying the parameter."
  type        = string
  default     = "secretsmanager"
  validation {
    condition     = contains(["secretsmanager", "ssm"], var.hmac_secret_source)
    error_message = "hmac_secret_source must be secretsmanager or ssm."
  }
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "ecs-wake"
  }
}
