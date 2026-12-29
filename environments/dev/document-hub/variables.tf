variable "document_hub_enabled" {
  description = "Master switch. False creates nothing. True creates the table and its alarms."
  type        = bool
  default     = false
}

variable "document_hub_function_enabled" {
  description = "Also create the role, function, aliases, log group and function alarms. Has no effect while document_hub_enabled is false."
  type        = bool
  default     = false
}

variable "identity_invoke_enabled" {
  description = "Let the function role invoke the document-hub alias of the Identity Lambda (account check). Has no effect while the function is off. The boundary must allow the same alias."
  type        = bool
  default     = false
}

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply a 12-digit AWS account ID."
  }
}

# ---- Table
variable "max_write_request_units" {
  description = "Write ceiling of the table in request units per second. Owner value, required when enabled. One write of a large document in a transaction uses about 2 units per KB, so a low ceiling rejects large documents."
  type        = number
  default     = null
  validation {
    condition     = var.max_write_request_units == null ? true : (var.max_write_request_units >= 1 && var.max_write_request_units <= 1000 && floor(var.max_write_request_units) == var.max_write_request_units)
    error_message = "max_write_request_units must be a whole number from 1 to 1000 (-1 would remove the ceiling)."
  }
}

variable "max_read_request_units" {
  description = "Read ceiling of the table in request units per second. Owner value, required when enabled."
  type        = number
  default     = null
  validation {
    condition     = var.max_read_request_units == null ? true : (var.max_read_request_units >= 1 && var.max_read_request_units <= 1000 && floor(var.max_read_request_units) == var.max_read_request_units)
    error_message = "max_read_request_units must be a whole number from 1 to 1000 (-1 would remove the ceiling)."
  }
}

# ---- Function (only read when both switches are on)
variable "permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps the execution role. Required for the function."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}

variable "lambda_handler" {
  description = "Java handler of the document hub build. No default: the application side has not fixed it yet."
  type        = string
  default     = null
}

variable "lambda_s3_bucket" {
  type    = string
  default = null
}

variable "lambda_s3_key" {
  type    = string
  default = null
}

variable "lambda_source_code_hash" {
  description = "Base64 SHA-256 of the zip. Used only at first creation: later changes are ignored (the release tool owns the code). Release with scripts/dev-lambda-release/release.sh, roll back with scripts/dev-lambda-release/rollback.sh."
  type        = string
  default     = null
}

variable "lambda_memory_mb" {
  type    = number
  default = 1024
  validation {
    condition     = var.lambda_memory_mb >= 512 && var.lambda_memory_mb <= 3008
    error_message = "lambda_memory_mb must be between 512 and 3008."
  }
}

variable "lambda_timeout_seconds" {
  type    = number
  default = 29
  validation {
    condition     = var.lambda_timeout_seconds >= 1 && var.lambda_timeout_seconds <= 29
    error_message = "lambda_timeout_seconds must be between 1 and 29 (the HTTP API limit is 30 seconds)."
  }
}

variable "reserved_concurrency" {
  description = "Concurrent execution cap. Owner value, required for the function. 0 stops every call and is the quickest way to stop the hub."
  type        = number
  default     = null
  validation {
    condition     = var.reserved_concurrency == null ? true : (var.reserved_concurrency >= 0 && var.reserved_concurrency <= 50)
    error_message = "reserved_concurrency must be between 0 and 50 (-1 would remove the cap)."
  }
}

# Cost basis (checked 2026-12-29): the AWS Lambda pricing page says "SnapStart pricing does not apply to supported Java
# managed runtimes". This root uses java21, so no SnapStart charge is expected. The first bill still needs a check (UNKNOWN).
# Effect: only versions published while this is true get a snapshot. The web and mcp aliases do not move in this plan.
# A Java snapshot is deleted after 14 days without an invocation. The next call then fails with SnapStartNotReadyException until a new snapshot is ready.
variable "snap_start_enabled" {
  description = "Faster first response (SnapStart). Java managed runtimes (java21 here) are not charged for SnapStart per the AWS Lambda pricing page (checked 2026-12-29). Applies only to versions published with it on; aliases move through the release tool."
  type        = bool
  default     = false
}

variable "web_alias_version" {
  description = "Version of the web alias. Used only at first creation (null follows the newest version). Later changes are not applied: the release tool owns the alias. Roll back with scripts/dev-lambda-release/rollback.sh."
  type        = string
  default     = null
}

variable "mcp_alias_version" {
  description = "Version of the mcp alias. Used only at first creation (null follows the newest version). Later changes are not applied: the release tool owns the alias. Roll back with scripts/dev-lambda-release/rollback.sh."
  type        = string
  default     = null
}

variable "environment" {
  description = "Non-secret environment variables of the application. The hub has no secret to read."
  type        = map(string)
  default     = {}
  validation {
    condition     = alltrue([for k in keys(var.environment) : !can(regex("(?i)(secret|password|private_?key|credential|api_?key|token)", k))])
    error_message = "An environment name looks like a secret. Secrets must not be environment values."
  }
  validation {
    condition     = alltrue([for v in values(var.environment) : !can(regex("://[^/\\s@]*:[^/\\s@]+@", v))])
    error_message = "An environment value contains URL credentials. The value is not shown."
  }

  # Web origin (RPL-633). Empty or the one approved origin only. The web routes on the platform root need the same value;
  # that cross-root equality is checked by the runbook procedure, not by this root.
  validation {
    condition     = try(contains(["", "https://devai.ranikunlabs.com"], var.environment["PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS"]), true)
    error_message = "PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS must be empty or the one approved https origin. The value is not shown."
  }

  # Document hub limits and write switch (RPL-633). Required only while document_hub_enabled is true. The values are checked
  # against the same ceilings the server uses (platform-services DocumentHubUnitSettings). Error messages name settings, never values.
  validation {
    condition     = !var.document_hub_enabled || length(sort(tolist(setsubtract(toset(["PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES", "PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES", "PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS", "PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES", "PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY", "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY", "PLATFORM_DOCUMENT_HUB_WRITES"]), toset(keys(var.environment)))))) == 0
    error_message = "Document hub is on, but these required settings are missing: ${join(", ", sort(tolist(setsubtract(toset(["PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES", "PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES", "PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS", "PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES", "PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY", "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE", "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY", "PLATFORM_DOCUMENT_HUB_WRITES"]), toset(keys(var.environment))))))}. Values are not shown."
  }

  validation {
    condition     = !var.document_hub_enabled || length([for n, c in { PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES = 10485760, PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES = 30, PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS = 200, PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES = 102400, PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE = 60, PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = 20, PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY = 500, PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = 10, PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY = 100 } : n if contains(keys(var.environment), n) && !try(can(regex("^[1-9][0-9]{0,11}$", var.environment[n])) && tonumber(var.environment[n]) <= c, false)]) == 0
    error_message = "Document hub numbers must be whole numbers from 1 up to the approved ceiling (no sign, space, leading zero or decimal). Check these settings, values are not shown: ${join(", ", [for n, c in { PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES = 10485760, PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES = 30, PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS = 200, PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES = 102400, PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE = 60, PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = 20, PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY = 500, PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = 10, PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY = 100 } : n if contains(keys(var.environment), n) && !try(can(regex("^[1-9][0-9]{0,11}$", var.environment[n])) && tonumber(var.environment[n]) <= c, false)])}"
  }

  validation {
    condition = !var.document_hub_enabled || alltrue([
      try(tonumber(var.environment["PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES"]) <= tonumber(var.environment["PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES"]), true),
      try(tonumber(var.environment["PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY"]) >= tonumber(var.environment["PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE"]), true),
      try(tonumber(var.environment["PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY"]) >= tonumber(var.environment["PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE"]), true),
    ])
    error_message = "Document hub relations are wrong: content bytes per document must not exceed the account storage bytes, and each per-day limit must not be below its per-minute limit. Values are not shown."
  }

  validation {
    condition     = !var.document_hub_enabled || try(contains(["enabled", "paused"], var.environment["PLATFORM_DOCUMENT_HUB_WRITES"]), false)
    error_message = "PLATFORM_DOCUMENT_HUB_WRITES must be exactly enabled or paused (lowercase, no spaces). The value is not shown."
  }
}

variable "log_retention_days" {
  type    = number
  default = 30
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.log_retention_days)
    error_message = "log_retention_days must be 1, 3, 5, 7, 14 or 30."
  }
}

# ---- Alarms
variable "alarm_topic_arns" {
  description = "SNS topics that receive the alarms. Empty creates the alarms without a recipient and prints a warning."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for arn in var.alarm_topic_arns : can(regex("^arn:aws:sns:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]+$", arn))])
    error_message = "alarm_topic_arns must be exact SNS topic ARNs."
  }
}

variable "write_usage_alarm_percent" {
  description = "Alert when average writes stay at this share of max_write_request_units for 15 minutes. A starting value, not measured."
  type        = number
  default     = 50
  validation {
    condition     = var.write_usage_alarm_percent >= 1 && var.write_usage_alarm_percent <= 100
    error_message = "write_usage_alarm_percent must be between 1 and 100."
  }
}

variable "read_usage_alarm_percent" {
  description = "Alert when average reads stay at this share of max_read_request_units for 15 minutes. 80 sits near the ceiling, so quiet use never trips it; a starting value, not measured."
  type        = number
  default     = 80
  validation {
    condition     = var.read_usage_alarm_percent >= 1 && var.read_usage_alarm_percent <= 100
    error_message = "read_usage_alarm_percent must be between 1 and 100."
  }
}

variable "transaction_conflicts_threshold" {
  description = "Rejected conflicting transactions in 5 minutes. A starting value, not measured."
  type        = number
  default     = 20
  validation {
    condition     = var.transaction_conflicts_threshold >= 1
    error_message = "transaction_conflicts_threshold must be at least 1."
  }
}

variable "lambda_errors_threshold" {
  description = "Failed executions in 5 minutes. A starting value, not measured."
  type        = number
  default     = 1
  validation {
    condition     = var.lambda_errors_threshold >= 1
    error_message = "lambda_errors_threshold must be at least 1."
  }
}

# ---- Extra alarms (RPL-633). Off by default: the alarms in alarms.tf are unchanged while this is false.
variable "document_hub_extra_alarms_enabled" {
  description = "Create the extra document hub alarms (table SystemErrors per hub operation, function Duration p95) in alarms.tf (RPL-633). Off by default."
  type        = bool
  default     = false
}
