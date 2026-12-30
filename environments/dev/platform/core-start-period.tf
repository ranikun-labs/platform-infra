# RPL-504: Core start grace, kept in code. Only start_period is replaced, so core_runtime (image, secret references and the
# other health check values, from the secret tfvars) is not overridden as a whole.
variable "core_health_check_start_period" {
  description = "Seconds after Core starts during which failed health checks are not counted. Null keeps core_runtime.health_check.start_period. A change creates a new baseline task definition; the service uses it from the next Core release."
  type        = number
  default     = null
  validation {
    condition = var.core_health_check_start_period == null ? true : (
      var.core_health_check_start_period >= 0 && var.core_health_check_start_period <= 300 &&
      floor(var.core_health_check_start_period) == var.core_health_check_start_period
    )
    error_message = "core_health_check_start_period must be null or a whole number from 0 to 300 (the ECS limit)."
  }
}

locals {
  core_health_check = merge(var.core_runtime.health_check, {
    start_period = var.core_health_check_start_period == null ? var.core_runtime.health_check.start_period : var.core_health_check_start_period
  })
}
