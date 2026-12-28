# Daily withdrawal deadline check (RPL-633). Read-only Lambda, one run a day. Off by default: with both switches off this file creates nothing.
# Module: modules/withdrawal-check (role, function, log group, schedule, alarms). Runbook: docs/runbooks/dev-withdrawal-check.md
#
# Two switches:
#   withdrawal_check_enabled           true: the function, role, log group and alarms (the Completed-missing alarm waits for the schedule).
#   withdrawal_check_schedule_enabled  true (needs the first): the daily run at 12:00 UTC. Off = run by hand only (first run check).
# Not here, on purpose: the permissions boundary (create it in release-boundaries; the ARN is an input), the alert topic (alarm_topic_arns
# above), the status table and its SSM parameter (environments/dev/platform). This root only reads their names.

variable "withdrawal_check_enabled" {
  description = "RPL-633: create the withdrawal check function, role, log group and alarms. False creates nothing."
  type        = bool
  default     = false
  # The check reads the hub table, so the hub's own switch must be on (the table is created by it).
  validation {
    condition     = !var.withdrawal_check_enabled || var.document_hub_enabled
    error_message = "withdrawal_check_enabled needs document_hub_enabled: the check reads the document hub table that switch creates."
  }
  # The check exists to alert. With no topic the failures reach nobody, so it is refused, not warned.
  validation {
    condition     = !var.withdrawal_check_enabled || length(var.alarm_topic_arns) > 0
    error_message = "withdrawal_check_enabled needs at least one alarm_topic_arns: otherwise no alarm reaches anyone."
  }
}

variable "withdrawal_check_schedule_enabled" {
  description = "RPL-633: create the daily schedule (12:00 UTC). Needs withdrawal_check_enabled."
  type        = bool
  default     = false
  validation {
    condition     = !var.withdrawal_check_schedule_enabled || var.withdrawal_check_enabled
    error_message = "withdrawal_check_schedule_enabled needs withdrawal_check_enabled."
  }
}

variable "withdrawal_check_account_status_table" {
  description = "Account status table name. Must equal the value of SSM /dev/platform/devai-grant/account-status-table (the tool refuses any other name)."
  type        = string
  default     = "dev-platform-account-status"
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{3,255}$", var.withdrawal_check_account_status_table))
    error_message = "withdrawal_check_account_status_table must be a DynamoDB table name."
  }
}

variable "withdrawal_check_permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps the function role. Required when enabled. Must allow only the actions in modules/withdrawal-check/main.tf."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_check_permissions_boundary_arn == null ? !var.withdrawal_check_enabled : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.withdrawal_check_permissions_boundary_arn))
    error_message = "withdrawal_check_permissions_boundary_arn is required when enabled, and must be an exact policy/dev-boundary/<name> ARN (no wildcard)."
  }
}

variable "withdrawal_check_scheduler_permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps the scheduler role (invoke of the one function). Required when the schedule is on. Output withdrawal_check_scheduler_boundary_arn of environments/dev/release-boundaries."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_check_scheduler_permissions_boundary_arn == null ? !var.withdrawal_check_schedule_enabled : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.withdrawal_check_scheduler_permissions_boundary_arn))
    error_message = "withdrawal_check_scheduler_permissions_boundary_arn is required when the schedule is on, and must be an exact policy/dev-boundary/<name> ARN (no wildcard)."
  }
}

# The ZIP: the two tool scripts at its root, built and reviewed outside this repository. All four are required when enabled.
variable "withdrawal_check_package_s3_bucket" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_check_package_s3_bucket == null ? !var.withdrawal_check_enabled : length(var.withdrawal_check_package_s3_bucket) > 0
    error_message = "withdrawal_check_package_s3_bucket is required when enabled."
  }
}

variable "withdrawal_check_package_s3_key" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_check_package_s3_key == null ? !var.withdrawal_check_enabled : length(var.withdrawal_check_package_s3_key) > 0
    error_message = "withdrawal_check_package_s3_key is required when enabled."
  }
}

variable "withdrawal_check_package_s3_object_version" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_check_package_s3_object_version == null ? !var.withdrawal_check_enabled : length(var.withdrawal_check_package_s3_object_version) > 0
    error_message = "withdrawal_check_package_s3_object_version is required when enabled (pins the exact object)."
  }
}

variable "withdrawal_check_package_source_code_hash" {
  description = "Base64 SHA-256 of the ZIP (44 characters). Required when enabled."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_check_package_source_code_hash == null ? !var.withdrawal_check_enabled : can(regex("^[A-Za-z0-9+/]{43}=$", var.withdrawal_check_package_source_code_hash))
    error_message = "withdrawal_check_package_source_code_hash must be the base64 SHA-256 of the ZIP (44 characters, ending in =)."
  }
}

module "withdrawal_check" {
  count  = var.withdrawal_check_enabled ? 1 : 0
  source = "../../../modules/withdrawal-check"

  aws_region                         = var.aws_region
  aws_account_id                     = var.aws_account_id
  tags                               = local.tags
  account_status_table_name          = var.withdrawal_check_account_status_table
  document_hub_table_name            = local.name
  permissions_boundary_arn           = var.withdrawal_check_permissions_boundary_arn
  scheduler_permissions_boundary_arn = var.withdrawal_check_scheduler_permissions_boundary_arn
  package_s3_bucket                  = var.withdrawal_check_package_s3_bucket
  package_s3_key                     = var.withdrawal_check_package_s3_key
  package_s3_object_version          = var.withdrawal_check_package_s3_object_version
  package_source_code_hash           = var.withdrawal_check_package_source_code_hash
  log_retention_days                 = var.log_retention_days
  alarm_topic_arns                   = var.alarm_topic_arns
  schedule_enabled                   = var.withdrawal_check_schedule_enabled
}

output "withdrawal_check_summary" {
  description = "RPL-633: what the withdrawal check creates. Null while the switch is off."
  value       = one(module.withdrawal_check[*].summary)
}
