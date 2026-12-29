# Inputs of the withdrawn-document erase function (RPL-633). Defaults are the approved settings; the root sets the switches.

variable "name" {
  type    = string
  default = "dev-platform-withdrawal-hub-erase"
}

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "account_status_table_name" {
  type = string
}

variable "document_hub_table_name" {
  type = string
}

variable "permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN capping the function role. Required when the root creates this module."
  type        = string
}

variable "scheduler_permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN capping the scheduler role. Required when the schedule is on."
  type        = string
  default     = null
}

variable "package_s3_bucket" {
  type = string
}

variable "package_s3_key" {
  type = string
}

variable "package_s3_object_version" {
  type = string
}

variable "package_source_code_hash" {
  description = "Base64 SHA-256 of the ZIP (44 characters, ending in =)."
  type        = string
}

variable "memory_mb" {
  type    = number
  default = 256
}

variable "timeout_seconds" {
  type    = number
  default = 900
}

variable "log_retention_days" {
  type    = number
  default = 60
}

variable "alarm_topic_arns" {
  type    = set(string)
  default = []
}

variable "mode" {
  description = "preview: count and report only. execute: delete document rows of withdrawn accounts from +24h after withdrawal until the +120h deadline."
  type        = string
  default     = "preview"
  validation {
    condition     = contains(["preview", "execute"], var.mode)
    error_message = "mode must be preview or execute."
  }
}

variable "include_late" {
  description = "Sets DEV_AI_HUB_ERASE_INCLUDE_LATE for the tool: whether accounts already past the deadline are also erased. Off by default."
  type        = bool
  default     = false
}

variable "schedule_enabled" {
  type    = bool
  default = false
}

variable "schedule_expression" {
  description = "11:00 UTC daily (20:00 Korea time)."
  type        = string
  default     = "cron(0 11 * * ? *)"
}

# TEMPORARY environment names. Confirm them against the Product implementation before any apply.
variable "start_after_hours" {
  description = "Hours after withdrawal before the first erase run may start (DEV_AI_HUB_ERASE_START_HOURS, temporary name)."
  type        = number
  default     = 24
}

variable "deadline_hours" {
  description = "Hours after withdrawal by which erasure must finish (DEV_AI_HUB_ERASE_DEADLINE_HOURS, temporary name). Owner target: 5 days, 120 hours."
  type        = number
  default     = 120
}

variable "batch_size" {
  description = "Accounts handled per run (DEV_AI_HUB_ERASE_BATCH_SIZE, temporary name)."
  type        = number
  default     = 10
}
