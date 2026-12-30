variable "region" { type = string }
variable "name" { type = string }
variable "cluster_arn" { type = string }
variable "vpc_id" { type = string }
variable "private_subnet_ids" { type = list(string) }
variable "namespace_id" { type = string }
variable "image" {
  type = string
  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.image))
    error_message = "Image must be pinned to a sha256 digest."
  }
}
variable "ecr_repository_arn" { type = string }
variable "container_port" { type = number }
variable "cpu" { type = number }
variable "memory" { type = number }
variable "desired_count" { type = number }
variable "environment" { type = map(string) }
variable "secrets" { type = map(string) }
variable "execution_secret_arns" { type = set(string) }
variable "execution_kms_key_arns" { type = set(string) }
variable "app_policy_json" {
  type    = string
  default = null
}
variable "health_check" {
  type = object({
    command      = list(string)
    interval     = number
    timeout      = number
    retries      = number
    start_period = number
  })
}
variable "log_retention_days" { type = number }
variable "tags" { type = map(string) }
variable "first_task_definition_arn" {
  type    = string
  default = null
}
variable "target_group_arn" {
  type    = string
  default = null
}
variable "health_check_grace_period_seconds" {
  type    = number
  default = 60
}

variable "cloudflared" {
  description = "Optional DEV Cloudflare Tunnel connector sharing the gateway Task network. Use a mirrored image and a dedicated Secrets Manager token."
  type = object({
    image              = string
    ecr_repository_arn = string
    token_secret_arn   = string
  })
  default = null
  validation {
    condition = var.cloudflared == null ? true : (
      can(regex("@sha256:[0-9a-f]{64}$", var.cloudflared.image)) &&
      can(regex("^arn:aws:ecr:[^:]+:[0-9]{12}:repository/.+$", var.cloudflared.ecr_repository_arn)) &&
      can(regex("^arn:aws:secretsmanager:[^:]+:[0-9]{12}:secret:.+$", var.cloudflared.token_secret_arn))
    )
    error_message = "The Tunnel connector requires a digest-pinned image, ECR repository ARN and Secrets Manager token ARN."
  }
}

variable "assign_public_ip" {
  type    = bool
  default = false
}

variable "volume_names" {
  description = "Ephemeral task-level volumes. Empty keeps the task definition unchanged."
  type        = set(string)
  default     = []
}

variable "app_mount_points" {
  description = "Mount points for the application container; each source_volume must be in volume_names. Empty keeps the container definition unchanged."
  type = list(object({
    source_volume  = string
    container_path = string
    read_only      = optional(bool, true)
  }))
  default = []
  validation {
    condition     = alltrue([for m in var.app_mount_points : contains(var.volume_names, m.source_volume)])
    error_message = "Every app mount point must reference a volume declared in volume_names."
  }
  validation {
    condition     = alltrue([for m in var.app_mount_points : startswith(m.container_path, "/")])
    error_message = "Mount container_path must be absolute."
  }
}

# Extra containers appended after the app (and cloudflared) definitions, passed through raw. Each entry is a
# complete ECS container definition. Default [] keeps the task definition byte-identical.
variable "additional_containers" {
  type    = list(any)
  default = []
}

# Extra ECR repositories the execution role may pull from (sidecar and init images). Default empty.
variable "additional_ecr_repository_arns" {
  type    = set(string)
  default = []
}

# Start conditions for the app container (for example an init container with SUCCESS). Default [].
variable "app_depends_on" {
  type = list(object({
    container_name = string
    condition      = string
  }))
  default = []
}

# Preservation inputs for services that already run in DEV. Defaults reproduce the previous module behavior
# (main), so an unset caller plans exactly as before. Live values are set in the environment's preserve input.
variable "execution_permissions_boundary_arn" {
  description = "IAM permissions boundary for the execution role. Null keeps the role unbounded (previous behavior)."
  type        = string
  default     = null
}

variable "task_permissions_boundary_arn" {
  description = "IAM permissions boundary for the task role. Null keeps the role unbounded (previous behavior)."
  type        = string
  default     = null
}

variable "assume_role_source_conditions" {
  description = "Add aws:SourceAccount and aws:SourceArn conditions to the task role trust policies. Changing it updates the live trust policy."
  type        = bool
  default     = false
}

variable "service_discovery_custom_health_check" {
  description = "Declare health_check_custom_config on the Cloud Map service. Default true matches main, which always declares it. Changing it replaces the Cloud Map service."
  type        = bool
  default     = true
}

# Existing roles (ARNs) to use instead of creating them. Null creates the roles as before. Finance uses roles created and
# bound to permission boundaries by the bootstrap root, so the infra apply role cannot create or redefine trust.
variable "existing_execution_role_arn" {
  type    = string
  default = null
  validation {
    condition     = var.existing_execution_role_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:role/[^/]+$", coalesce(var.existing_execution_role_arn, "")))
    error_message = "existing_execution_role_arn must be an IAM role ARN without a path."
  }
}

variable "existing_task_role_arn" {
  type    = string
  default = null
  validation {
    condition     = var.existing_task_role_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:role/[^/]+$", coalesce(var.existing_task_role_arn, "")))
    error_message = "existing_task_role_arn must be an IAM role ARN without a path."
  }
}

variable "existing_discovery_service_arn" {
  description = "Existing Cloud Map service ARN; caller owns its lifecycle. Null creates a service in this module."
  type        = string
  default     = null
}

# RPL-649: per-service secret boundary. Null keeps the current behaviour (no name check). Set: every declared secret
# must be an exact ARN in this account, region and <environment>/<service>/ path, or an exact entry in shared_exceptions
# with a reason, and the execution role grants must equal the declared set.
variable "secret_scope" {
  description = "Optional secret scope for this service. Account, region, environment and service name form the path <environment>/<service>/. shared_exceptions: exact base ARN -> reason (Owner list, shared secrets such as trusted-context keys or the gateway secret)."
  type = object({
    account_id        = string
    region            = string
    environment       = string
    service           = string
    shared_exceptions = optional(map(string), {})
  })
  default = null

  validation {
    condition = var.secret_scope == null ? true : (
      can(regex("^[0-9]{12}$", var.secret_scope.account_id)) &&
      can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", var.secret_scope.region)) &&
      can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.secret_scope.environment)) &&
      can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.secret_scope.service))
    )
    error_message = "secret_scope needs a 12-digit account id, a region, and lowercase environment and service names (no slash, wildcard or dot)."
  }

  validation {
    condition = var.secret_scope == null ? true : alltrue([for arn, reason in var.secret_scope.shared_exceptions :
      can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", arn)) &&
      !can(regex("/\\.\\.?(/|$)", arn)) && !strcontains(arn, "//") && trimspace(reason) != "" &&
      try(split(":", arn)[1] == "aws" && split(":", arn)[3] == var.secret_scope.region && split(":", arn)[4] == var.secret_scope.account_id, false) &&
      try(startswith(split(":secret:", arn)[1], "${var.secret_scope.environment}/") || startswith(split(":secret:", arn)[1], "ranikun/${var.secret_scope.environment}/"), false)
    ])
    error_message = "Each shared_exceptions key must be an exact Secrets Manager base ARN of this account, region and partition, under <environment>/ or ranikun/<environment>/ (no wildcard, no JSON key, no dot segment, no double slash), with a non-empty reason."
  }
}
