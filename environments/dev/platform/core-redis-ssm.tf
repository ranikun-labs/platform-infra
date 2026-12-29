# RPL-636: read the Core's Redis password from SSM instead of Secrets Manager. A boolean only: the value is one
# entry of core_runtime.secrets (PLATFORM_IDENTITY_REDIS_PASSWORD, set in the secret tfvars, not in this repo), and only
# that entry's valueFrom changes. Every other secret and the old Secrets Manager grant stay as they are.
# The execution role must already be able to read the parameter (core_execution_ssm_enabled), so this switch refuses to plan
# without it. Default false: the Core task definition is exactly as before. DEV does not turn it on in dev-pinned.tfvars yet.
# Same delete rule as gateway-internal-ssm.tf: a changed container definition replaces the baseline revision, and the
# baseline has skip_destroy = true (modules/ecs-service), so the old revision stays in AWS.
variable "core_redis_from_ssm_enabled" {
  description = "Point the Core container's PLATFORM_IDENTITY_REDIS_PASSWORD at the SSM parameter /ranikun/dev/shared/redis/password. Requires core_execution_ssm_enabled = true and the key present in core_runtime.secrets. False keeps the Secrets Manager reference from core_runtime.secrets. A new task definition revision is only used after a Core release (see docs/runbooks/dev-ecs-execution-boundary.md)."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.core_redis_from_ssm_enabled || var.core_execution_ssm_enabled
    error_message = "core_redis_from_ssm_enabled needs core_execution_ssm_enabled = true first. Otherwise the Core task cannot read the parameter."
  }

  validation {
    condition     = !var.core_redis_from_ssm_enabled || contains(keys(var.core_runtime.secrets), "PLATFORM_IDENTITY_REDIS_PASSWORD")
    error_message = "core_redis_from_ssm_enabled changes an existing key only: core_runtime.secrets must already contain PLATFORM_IDENTITY_REDIS_PASSWORD."
  }
}

locals {
  # Fixed name and path: a changed name is a reviewed diff. The same parameter is granted in core-execution-ssm.tf.
  core_redis_secret_key = "PLATFORM_IDENTITY_REDIS_PASSWORD"
  core_redis_ssm_arn    = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/shared/redis/password"

  # Empty when off, so merge() in services.tf returns the same map as before.
  core_redis_secret_override = var.core_redis_from_ssm_enabled ? { (local.core_redis_secret_key) = local.core_redis_ssm_arn } : {}
}
