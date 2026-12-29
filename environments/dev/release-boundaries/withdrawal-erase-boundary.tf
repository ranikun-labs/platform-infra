# ---- Withdrawn-document erase ceilings (RPL-633). Both OFF by default: nothing is created while a switch is false.
# 1. /dev-boundary/dev-platform-withdrawal-hub-erase: ceiling of the erase function role. Same statements as the role policies, from
#    the shared module modules/withdrawal-erase-policy (one source for the role and this ceiling, so they cannot drift apart).
# 2. /dev-boundary/dev-platform-withdrawal-hub-erase-scheduler: ceiling of the daily scheduler role (invoke of the one function).
#
# Order: (a) an administrator applies this root locally (Owner Gate; CI never applies this root). (b) Copy the two output ARNs to
# environments/dev/document-hub: withdrawal_erase_permissions_boundary_arn and withdrawal_erase_scheduler_permissions_boundary_arn.
# (c) Only then turn on the function in document-hub. Turning a switch off after creation fails the plan (prevent_destroy).
# Runbook: docs/runbooks/dev-withdrawal-erase.md.

variable "withdrawal_erase_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-withdrawal-hub-erase (RPL-633), the erase function role ceiling. Off by default."
  type        = bool
  default     = false
}

variable "withdrawal_erase_scheduler_boundary_enabled" {
  description = "Create /dev-boundary/dev-platform-withdrawal-hub-erase-scheduler (RPL-633), the scheduler role ceiling. Off by default."
  type        = bool
  default     = false
}

module "withdrawal_erase_policy" {
  source        = "../../../modules/withdrawal-erase-policy"
  write_enabled = true

  aws_region     = var.aws_region
  aws_account_id = var.aws_account_id
}

resource "aws_iam_policy" "withdrawal_erase" {
  count  = var.withdrawal_erase_boundary_enabled ? 1 : 0
  name   = "dev-platform-withdrawal-hub-erase"
  path   = "/dev-boundary/"
  policy = module.withdrawal_erase_policy.function_boundary_json

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "withdrawal_erase_scheduler" {
  count  = var.withdrawal_erase_scheduler_boundary_enabled ? 1 : 0
  name   = "dev-platform-withdrawal-hub-erase-scheduler"
  path   = "/dev-boundary/"
  policy = module.withdrawal_erase_policy.scheduler_boundary_json

  lifecycle {
    prevent_destroy = true
  }
}

output "withdrawal_erase_boundary_arn" {
  description = "ARN of the erase function role ceiling (RPL-633). Set as withdrawal_erase_permissions_boundary_arn in environments/dev/document-hub. Null while off."
  value       = one(aws_iam_policy.withdrawal_erase[*].arn)
}

output "withdrawal_erase_scheduler_boundary_arn" {
  description = "ARN of the erase scheduler role ceiling (RPL-633). Set as withdrawal_erase_scheduler_permissions_boundary_arn in environments/dev/document-hub. Null while off."
  value       = one(aws_iam_policy.withdrawal_erase_scheduler[*].arn)
}
