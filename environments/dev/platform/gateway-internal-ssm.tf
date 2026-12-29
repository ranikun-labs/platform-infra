# RPL-636: read the Gateway's internal secret from SSM instead of Secrets Manager. A boolean only: the value is one
# entry of gateway_runtime.secrets (set in the secret tfvars, not in this repo), and only that entry's valueFrom changes.
# Every other secret and the old Secrets Manager grant stay as they are. The execution role must already be able to
# read the parameter (gateway_execution_ssm_enabled), so this switch refuses to plan without it.
# Default false: the code default keeps the Gateway task definition as before. DEV turns it on in dev-pinned.tfvars.
variable "gateway_internal_from_ssm_enabled" {
  description = "Point the Gateway container's PLATFORM_GATEWAY_INTERNAL_SECRET at the SSM parameter /ranikun/dev/shared/gateway-internal. Requires gateway_execution_ssm_enabled = true and the key present in gateway_runtime.secrets. False keeps the Secrets Manager reference from gateway_runtime.secrets. A new task definition revision is only used after a release (see docs/runbooks/dev-ecs-execution-boundary.md)."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.gateway_internal_from_ssm_enabled || var.gateway_execution_ssm_enabled
    error_message = "gateway_internal_from_ssm_enabled needs gateway_execution_ssm_enabled = true first. Otherwise the Gateway task cannot read the parameter."
  }

  validation {
    condition     = !var.gateway_internal_from_ssm_enabled || contains(keys(var.gateway_runtime.secrets), "PLATFORM_GATEWAY_INTERNAL_SECRET")
    error_message = "gateway_internal_from_ssm_enabled changes an existing key only: gateway_runtime.secrets must already contain PLATFORM_GATEWAY_INTERNAL_SECRET."
  }
}

locals {
  # Fixed name and path: a changed name is a reviewed diff. The same parameter is granted in gateway-execution-ssm.tf.
  gateway_internal_secret_key = "PLATFORM_GATEWAY_INTERNAL_SECRET"
  gateway_internal_ssm_arn    = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/shared/gateway-internal"

  # Empty when off, so merge() below returns the same map as before.
  gateway_internal_secret_override = var.gateway_internal_from_ssm_enabled ? { (local.gateway_internal_secret_key) = local.gateway_internal_ssm_arn } : {}
}
