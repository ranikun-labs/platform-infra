variable "aws_region" { type = string }

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "name_prefix" {
  description = "Same value as the DEV platform root. The three HTTP APIs are looked up by the names that root gives them."
  type        = string
  validation {
    condition     = can(regex("(^|-)dev(-|$)", var.name_prefix))
    error_message = "name_prefix must contain a hyphen-delimited dev segment."
  }
}

variable "devai_alarms_enabled" {
  description = "Create the DevAI alarms, the SNS topic and the monthly budget. Default false: this root plans nothing."
  type        = bool
  default     = false
  nullable    = false
}

variable "alarm_notifications_enabled" {
  description = "Set false to silence every CloudWatch alarm without deleting it (the state still changes in the console). The budget is not covered by this switch."
  type        = bool
  default     = true
  nullable    = false
}

variable "alert_email" {
  description = "Optional. Null (default) means the operator subscribes by hand in the SNS console, so the address never reaches Terraform. When set, the address is stored in plain text in the state and in saved plans."
  type        = string
  default     = null
  sensitive   = true
  validation {
    condition     = var.alert_email == null ? true : can(regex("^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$", var.alert_email))
    error_message = "alert_email must be null or one email address."
  }
}

variable "monthly_budget_usd" {
  description = "Monthly budget (USD) for the whole DEV account. Required when devai_alarms_enabled is true. No default: the current monthly spend is not recorded in this repository, and a guess would either alert every month or never."
  type        = number
  default     = null
  validation {
    condition     = var.monthly_budget_usd == null ? !var.devai_alarms_enabled : var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0 and is required when devai_alarms_enabled is true."
  }
}

variable "aurora_cluster_identifier" {
  description = "Aurora cluster identifier of the shared DEV database (environments/dev/shared names it dev-shared). Required when devai_alarms_enabled is true. No default: a wrong name gives an alarm that never has data."
  type        = string
  default     = null
  validation {
    condition     = var.aurora_cluster_identifier == null ? !var.devai_alarms_enabled : can(regex("^[a-z][a-z0-9-]{0,62}$", var.aurora_cluster_identifier))
    error_message = "aurora_cluster_identifier must be a lowercase RDS cluster identifier and is required when devai_alarms_enabled is true."
  }
}

# Thresholds. The Lambda and HTTP API ones are compared with a 5-minute sum. They are starting values for an open beta
# with little traffic, not measured baselines. Adjust them after two weeks of real data.

variable "lambda_errors_threshold" {
  description = "Function errors (crash, timeout) in 5 minutes. 3 ignores a single failed call and still reports a broken deploy within a few requests."
  type        = number
  default     = 3
  validation {
    condition     = var.lambda_errors_threshold >= 1
    error_message = "lambda_errors_threshold must be at least 1."
  }
}

variable "lambda_throttles_threshold" {
  description = "Rejected invocations in 5 minutes. 5 ignores a one-off burst. Throttles are user-visible failures, so this stays low."
  type        = number
  default     = 5
  validation {
    condition     = var.lambda_throttles_threshold >= 1
    error_message = "lambda_throttles_threshold must be at least 1."
  }
}

# RPL-605: p99 latency for the two public OAuth and MCP functions only. 8000 ms is 80% of their 10 s timeout.
# Cost: one standard alarm is about 0.10 USD per month at the public list price (region price not checked here).
# Limits: with little traffic a 5-minute window holds a few samples, so p99 is close to the maximum of those samples.
variable "lambda_duration_p99_threshold_ms" {
  description = "Duration p99 in ms over 5 minutes, alarm when at least 2 of the last 3 windows reach it (MCP and OAuth only, RPL-605)."
  type        = number
  default     = 8000
  validation {
    condition     = var.lambda_duration_p99_threshold_ms >= 1000 && var.lambda_duration_p99_threshold_ms <= 10000
    error_message = "lambda_duration_p99_threshold_ms must be between 1000 and 10000 (ms)."
  }
}

variable "api_5xx_threshold" {
  description = "HTTP API 5xx responses in 5 minutes. Slightly above the Lambda error threshold because one user retrying can produce a few."
  type        = number
  default     = 5
  validation {
    condition     = var.api_5xx_threshold >= 1
    error_message = "api_5xx_threshold must be at least 1."
  }
}

variable "api_requests_threshold" {
  description = "Requests per HTTP API in 5 minutes, for two periods in a row. 1500 is half of what the platform root's default stage limit lets through (10 requests/s x 300 s = 3000). Keep it below that ceiling, otherwise the alarm may never fire."
  type        = number
  default     = 1500
  validation {
    condition     = var.api_requests_threshold >= 1
    error_message = "api_requests_threshold must be at least 1."
  }
}

variable "ses_bounce_rate_threshold" {
  description = "Account bounce rate as a fraction. 0.02 (2%) is the alarm value in the SES guide."
  type        = number
  default     = 0.02
  validation {
    condition     = var.ses_bounce_rate_threshold > 0 && var.ses_bounce_rate_threshold < 1
    error_message = "ses_bounce_rate_threshold is a fraction between 0 and 1 (0.02 means 2%)."
  }
}

variable "ses_complaint_rate_threshold" {
  description = "Account complaint rate as a fraction. 0.001 (0.1%) is the alarm value in the SES guide."
  type        = number
  default     = 0.001
  validation {
    condition     = var.ses_complaint_rate_threshold > 0 && var.ses_complaint_rate_threshold < 1
    error_message = "ses_complaint_rate_threshold is a fraction between 0 and 1 (0.001 means 0.1%)."
  }
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "devai-alarms"
  }
}
