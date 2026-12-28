# RPL-636: let the Gateway execution role read one SSM parameter, next to the Secrets Manager secrets it reads today.
# A boolean only: the ARNs are built here from aws_region and aws_account_id, so no account ID is committed and
# gateway_preserve (an object from the secret tfvars) is not overridden as a whole.
# This does not change what the container reads: task definition secrets keep their current references.
variable "gateway_execution_ssm_enabled" {
  description = "Move the Gateway execution role to its SSM-aware permissions boundary and grant ssm:GetParameters on the gateway-internal parameter. The boundary comes from environments/dev/release-boundaries (apply that root first). False keeps gateway_preserve's boundary and the current grants."
  type        = bool
  default     = false
  nullable    = false
}

locals {
  # Fixed names, not variables: a changed name is a reviewed diff. The boundary name matches ecs-execution.tf in
  # release-boundaries, which already allows the old secrets and this parameter.
  gateway_execution_boundary_arn = (
    var.gateway_execution_ssm_enabled
    ? "arn:aws:iam::${var.aws_account_id}:policy/dev-boundary/ranikun-platform-dev-gateway-execution-ssm"
    : var.gateway_preserve.execution_permissions_boundary_arn
  )
  gateway_execution_ssm_arns = var.gateway_execution_ssm_enabled ? toset([
    "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/shared/gateway-internal",
  ]) : toset([])
}
