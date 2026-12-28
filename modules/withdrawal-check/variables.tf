# Daily withdrawal deadline check (RPL-633). Called by environments/dev/document-hub only when its switch is on.
# The caller validates the inputs. This module creates the role, function, log group, schedule and alarms.

variable "name" {
  type    = string
  default = "dev-platform-withdrawal-check"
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

# Table names. Must equal the values the tool checks against SSM and its own constants (see dev_ai_account_erasure.py).

variable "document_hub_table_name" {
  type = string
}

variable "permissions_boundary_arn" {
  description = "Ceiling of the function role. Must be a boundary that allows exactly the actions listed in main.tf. Not the document hub's boundary."
  type        = string
}

variable "scheduler_permissions_boundary_arn" {
  description = "Ceiling of the scheduler role (invoke of this one function). Exact boundary ARN from environments/dev/release-boundaries."
  type        = string
  default     = null
}

variable "account_status_table_name" {
  type = string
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
  description = "Base64 SHA-256 of the zip."
  type        = string
}

variable "memory_mb" {
  type    = number
  default = 256
}

# Must exceed the tool's worst case (its own time budget reserves 30 s) and the 120 s the permissions were sized for.
variable "timeout_seconds" {
  type    = number
  default = 300
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "alarm_topic_arns" {
  type    = set(string)
  default = []
}

variable "schedule_enabled" {
  description = "Create the daily schedule. False: the function can still be invoked by hand for the first run, and the missing-run alarm stays off."
  type        = bool
  default     = false
}

variable "schedule_expression" {
  description = "Once a day at 12:00 UTC (21:00 KST). The UTC day boundary of the alarm window is 12 hours away, so a run that starts or ends late cannot move into the next window."
  type        = string
  default     = "cron(0 12 * * ? *)"
}
