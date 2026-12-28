# ---- Withdrawal check ceilings (RPL-633). Both OFF by default: nothing is created while a switch is false.
# 1. /dev-boundary/dev-platform-withdrawal-check: ceiling of the function role. Same statements as the role policy, from the shared module
#    modules/withdrawal-check-policy (one source for the role and this ceiling, so they cannot drift apart).
# 2. /dev-boundary/dev-platform-withdrawal-check-scheduler: ceiling of the daily scheduler role (invoke of the one function).
#
# Order: (a) an administrator applies this root locally (Owner Gate; CI never applies this root). (b) Copy the two output ARNs to
# environments/dev/document-hub: withdrawal_check_permissions_boundary_arn and withdrawal_check_scheduler_permissions_boundary_arn.
# (c) Only then turn on the function in document-hub. Turning a switch off after creation fails the plan (prevent_destroy).
# Runbook: docs/runbooks/dev-withdrawal-check.md, section 2.

variable "withdrawal_check_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-withdrawal-check (RPL-633), the function role ceiling. Off by default."
  type        = bool
  default     = false
}

variable "withdrawal_check_scheduler_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-withdrawal-check-scheduler (RPL-633), the scheduler role ceiling. Off by default."
  type        = bool
  default     = false
}

module "withdrawal_check_policy" {
  source = "../../../modules/withdrawal-check-policy"

  aws_region     = var.aws_region
  aws_account_id = var.aws_account_id
}

resource "aws_iam_policy" "withdrawal_check" {
  count  = var.withdrawal_check_boundary_enabled ? 1 : 0
  name   = "dev-platform-withdrawal-check"
  path   = "/dev-boundary/"
  policy = module.withdrawal_check_policy.function_boundary_json

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "withdrawal_check_scheduler" {
  count  = var.withdrawal_check_scheduler_boundary_enabled ? 1 : 0
  name   = "dev-platform-withdrawal-check-scheduler"
  path   = "/dev-boundary/"
  policy = module.withdrawal_check_policy.scheduler_boundary_json

  lifecycle {
    prevent_destroy = true
  }
}

output "withdrawal_check_boundary_arn" {
  description = "ARN of the withdrawal check function role ceiling (RPL-633). Set as withdrawal_check_permissions_boundary_arn in environments/dev/document-hub. Null while off."
  value       = one(aws_iam_policy.withdrawal_check[*].arn)
}

output "withdrawal_check_scheduler_boundary_arn" {
  description = "ARN of the withdrawal check scheduler role ceiling (RPL-633). Set as withdrawal_check_scheduler_permissions_boundary_arn in environments/dev/document-hub. Null while off."
  value       = one(aws_iam_policy.withdrawal_check_scheduler[*].arn)
}
