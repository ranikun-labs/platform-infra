# ---- Withdrawn-document erase (RPL-633). Off by default: with the switch off this file creates nothing.
# Module: modules/withdrawal-erase (role, policies, function, log group, schedule, alarms). Runbook: docs/runbooks/dev-withdrawal-erase.md
#
# Switches:
#   withdrawal_erase_enabled            true: the function, role, log group, alarms. Needs document_hub_enabled and an alert topic.
#   withdrawal_erase_schedule_enabled   true (needs the first): the daily run at 11:00 UTC. Off = run by hand only.
#   withdrawal_erase_mode               preview (default) reports only. execute deletes withdrawn accounts' document-hub rows (ACCT#, RL#).
#                                       Sign-up data, the account-status row and other products' data are never deleted. Execute needs
#                                       withdrawal_erase_execute_approval_id (the Owner's approval number). Switching only changes one environment variable.
#   withdrawal_erase_include_late       false (default). True also erases accounts already past the deadline. Needs execute mode and a
#                                       separate withdrawal_erase_include_late_approval_id that differs from the execute approval.
# Not here, on purpose: the two permissions ceilings (release-boundaries, environments/dev/release-boundaries/withdrawal-erase-boundary.tf),
# the alert topic (alarm_topic_arns above), the hub table (document-hub root), the account-status table (environments/dev/platform).

variable "withdrawal_erase_enabled" {
  description = "RPL-633: create the withdrawn-document erase function, role, log group and alarms. False creates nothing."
  type        = bool
  default     = false
  # The erase reads and deletes the hub table, so the hub switch must be on (the table is created by it).
  validation {
    condition     = !var.withdrawal_erase_enabled || var.document_hub_enabled
    error_message = "withdrawal_erase_enabled needs document_hub_enabled: the erase works on the document hub table that switch creates."
  }
  # The erase exists to alert on overdue and failed runs. With no topic the alarms reach nobody, so it is refused, not warned.
  validation {
    condition     = !var.withdrawal_erase_enabled || length(var.alarm_topic_arns) > 0
    error_message = "withdrawal_erase_enabled needs at least one alarm_topic_arns: otherwise no alarm reaches anyone."
  }
}

variable "withdrawal_erase_schedule_enabled" {
  description = "RPL-633: create the daily schedule (11:00 UTC). Needs withdrawal_erase_enabled."
  type        = bool
  default     = false
  validation {
    condition     = !var.withdrawal_erase_schedule_enabled || var.withdrawal_erase_enabled
    error_message = "withdrawal_erase_schedule_enabled needs withdrawal_erase_enabled."
  }
}

variable "withdrawal_erase_mode" {
  description = "RPL-633: preview (default) or execute. Changing it changes only the function's environment variable."
  type        = string
  default     = "preview"
  validation {
    condition     = contains(["preview", "execute"], var.withdrawal_erase_mode)
    error_message = "withdrawal_erase_mode must be preview or execute."
  }
}

variable "withdrawal_erase_execute_approval_id" {
  description = "RPL-633: the Owner's approval number for execute mode. Required when withdrawal_erase_mode is execute. Not a secret."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_erase_mode == "preview" || (var.withdrawal_erase_execute_approval_id == null ? false : length(trimspace(var.withdrawal_erase_execute_approval_id)) > 0)
    error_message = "execute mode needs withdrawal_erase_execute_approval_id (the Owner's approval number)."
  }
}

variable "withdrawal_erase_include_late_approval_id" {
  description = "RPL-633: a separate Owner approval number for including late accounts. Needed only when withdrawal_erase_include_late is true."
  type        = string
  default     = null
  validation {
    condition     = !var.withdrawal_erase_include_late || (var.withdrawal_erase_mode == "execute" && try(trimspace(var.withdrawal_erase_include_late_approval_id), "") != "" && try(trimspace(var.withdrawal_erase_include_late_approval_id), "") != try(trimspace(var.withdrawal_erase_execute_approval_id), ""))
    error_message = "include_late needs execute mode and its own non-blank withdrawal_erase_include_late_approval_id. Spaces are trimmed; it must differ from the execute approval number after trimming."
  }
}

variable "withdrawal_erase_include_late" {
  description = "RPL-633: also erase accounts already past the deadline (DEV_AI_HUB_ERASE_INCLUDE_LATE). Off by default."
  type        = bool
  default     = false
}

variable "withdrawal_erase_account_status_table" {
  description = "Account status table name. Must equal the value of SSM /dev/platform/devai-grant/account-status-table (the tool refuses any other name)."
  type        = string
  default     = "dev-platform-account-status"
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{3,255}$", var.withdrawal_erase_account_status_table))
    error_message = "withdrawal_erase_account_status_table must be a DynamoDB table name."
  }
}

variable "withdrawal_erase_permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps the function role. Required when enabled. Must allow only the statements in modules/withdrawal-erase-policy."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_erase_permissions_boundary_arn == null ? !var.withdrawal_erase_enabled : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.withdrawal_erase_permissions_boundary_arn))
    error_message = "withdrawal_erase_permissions_boundary_arn is required when enabled, and must be an exact policy/dev-boundary/<name> ARN (no wildcard)."
  }
}

variable "withdrawal_erase_scheduler_permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps the scheduler role (invoke of the one function). Required when the schedule is on."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_erase_scheduler_permissions_boundary_arn == null ? !var.withdrawal_erase_schedule_enabled : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.withdrawal_erase_scheduler_permissions_boundary_arn))
    error_message = "withdrawal_erase_scheduler_permissions_boundary_arn is required when the schedule is on, and must be an exact policy/dev-boundary/<name> ARN (no wildcard)."
  }
}

# The ZIP: the reviewed erase tool scripts at its root, built outside this repository. All four are required when enabled.
variable "withdrawal_erase_package_s3_bucket" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_erase_package_s3_bucket == null ? !var.withdrawal_erase_enabled : length(var.withdrawal_erase_package_s3_bucket) > 0
    error_message = "withdrawal_erase_package_s3_bucket is required when enabled."
  }
}

variable "withdrawal_erase_package_s3_key" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_erase_package_s3_key == null ? !var.withdrawal_erase_enabled : length(var.withdrawal_erase_package_s3_key) > 0
    error_message = "withdrawal_erase_package_s3_key is required when enabled."
  }
}

variable "withdrawal_erase_package_s3_object_version" {
  type    = string
  default = null
  validation {
    condition     = var.withdrawal_erase_package_s3_object_version == null ? !var.withdrawal_erase_enabled : length(var.withdrawal_erase_package_s3_object_version) > 0
    error_message = "withdrawal_erase_package_s3_object_version is required when enabled (pins the exact object)."
  }
}

variable "withdrawal_erase_package_source_code_hash" {
  description = "Base64 SHA-256 of the ZIP (44 characters). Required when enabled."
  type        = string
  default     = null
  validation {
    condition     = var.withdrawal_erase_package_source_code_hash == null ? !var.withdrawal_erase_enabled : can(regex("^[A-Za-z0-9+/]{43}=$", var.withdrawal_erase_package_source_code_hash))
    error_message = "withdrawal_erase_package_source_code_hash must be the base64 SHA-256 of the ZIP (44 characters, ending in =)."
  }
}

module "withdrawal_erase" {
  count  = var.withdrawal_erase_enabled ? 1 : 0
  source = "../../../modules/withdrawal-erase"

  aws_region                         = var.aws_region
  aws_account_id                     = var.aws_account_id
  tags                               = local.tags
  account_status_table_name          = var.withdrawal_erase_account_status_table
  document_hub_table_name            = local.name
  permissions_boundary_arn           = var.withdrawal_erase_permissions_boundary_arn
  scheduler_permissions_boundary_arn = var.withdrawal_erase_scheduler_permissions_boundary_arn
  package_s3_bucket                  = var.withdrawal_erase_package_s3_bucket
  package_s3_key                     = var.withdrawal_erase_package_s3_key
  package_s3_object_version          = var.withdrawal_erase_package_s3_object_version
  package_source_code_hash           = var.withdrawal_erase_package_source_code_hash
  alarm_topic_arns                   = var.alarm_topic_arns
  schedule_enabled                   = var.withdrawal_erase_schedule_enabled
  mode                               = var.withdrawal_erase_mode
  include_late                       = var.withdrawal_erase_include_late
  start_after_hours                  = var.withdrawal_erase_start_after_hours
  deadline_hours                     = var.withdrawal_erase_deadline_hours
  batch_size                         = var.withdrawal_erase_batch_size
}

output "withdrawal_erase_summary" {
  description = "RPL-633: what the withdrawn-document erase creates. Null while the switch is off."
  value       = one(module.withdrawal_erase[*].summary)
}

# TEMPORARY environment names (see the module). Owner target: finish within 5 days (120 h). Start 24 h after withdrawal.
variable "withdrawal_erase_deadline_hours" {
  description = "Hours after withdrawal by which erasure must finish. Owner target 120 (5 days). Maximum 120."
  type        = number
  default     = 120
  validation {
    condition     = var.withdrawal_erase_deadline_hours >= 1 && var.withdrawal_erase_deadline_hours <= 120
    error_message = "deadline_hours must be between 1 and 120."
  }
}

variable "withdrawal_erase_start_after_hours" {
  description = "Hours after withdrawal before the first erase run may start. Default 24."
  type        = number
  default     = 24
  validation {
    condition     = var.withdrawal_erase_start_after_hours >= 0 && var.withdrawal_erase_start_after_hours < var.withdrawal_erase_deadline_hours
    error_message = "start_after_hours must be at least 0 and less than deadline_hours."
  }
}

variable "withdrawal_erase_batch_size" {
  description = "Accounts per erase run. Default 10."
  type        = number
  default     = 10
  validation {
    condition     = var.withdrawal_erase_batch_size >= 1 && var.withdrawal_erase_batch_size <= 10
    error_message = "batch_size must be between 1 and 10."
  }
}
