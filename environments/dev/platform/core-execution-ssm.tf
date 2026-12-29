# RPL-636: let the Core execution role read one SSM parameter (the Redis password), next to the Secrets Manager secrets it reads today.
# Same shape as gateway-execution-ssm.tf: a boolean only. The ARNs are built here from aws_region and aws_account_id, so no
# account ID is committed and core_preserve (an object from the secret tfvars) is not overridden as a whole.
# Default false. Off keeps core_preserve's boundary and the current grants. This does not change what the container reads.
variable "core_execution_ssm_enabled" {
  description = "Move the Core execution role to its SSM-aware permissions boundary and grant ssm:GetParameters on the Redis password parameter. The boundary comes from environments/dev/release-boundaries (apply that root first, and its core inputs must list this parameter). False keeps core_preserve's boundary and the current grants."
  type        = bool
  default     = false
  nullable    = false
}

locals {
  # Fixed names, not variables: a changed name is a reviewed diff. The boundary name matches ecs-execution.tf in
  # release-boundaries, which already allows the old secrets and this parameter (its inputs are set per service there).
  core_execution_boundary_arn = (
    var.core_execution_ssm_enabled
    ? "arn:aws:iam::${var.aws_account_id}:policy/dev-boundary/ranikun-platform-dev-core-execution-ssm"
    : var.core_preserve.execution_permissions_boundary_arn
  )
  core_execution_ssm_arns = var.core_execution_ssm_enabled ? toset([
    "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/shared/redis/password",
  ]) : toset([])
}
