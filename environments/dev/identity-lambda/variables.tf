variable "aws_region" { type = string }

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "identity_lambda_enabled" {
  description = "Create the Identity Lambda, role, policies, log group, secrets and API integration. Off by default: with false this root plans nothing."
  type        = bool
  default     = false
}

# ---- Existing tables (reused, not created here). Names come from the RPL-446 investigation; confirm against the live DEV account before plan.
variable "account_status_table_name" {
  description = "Existing DynamoDB account status table (reused). Lambda gets GetItem, PutItem, UpdateItem only."
  type        = string
  default     = "dev-platform-account-status"
}

variable "handoff_table_name" {
  description = "Existing DynamoDB identity handoff table (reused). Lambda gets PutItem only."
  type        = string
  default     = "dev-platform-identity-handoff"
}

# ---- New identity table (credential and login ID store). Off until the contract that needs it is in force.
variable "create_identity_table" {
  description = "Create the new Dev AI identity table (pk/sk, ttl, PITR, deletion protection) and grant the Lambda its item-level actions."
  type        = bool
  default     = false
}

variable "identity_table_name" {
  type    = string
  default = "dev-platform-identity"
}

# ---- Lambda
variable "lambda_filename" {
  description = "Local path of the :app:lambdaZip artifact. Set exactly one of lambda_filename or lambda_s3_bucket+lambda_s3_key when enabled."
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
  description = "Base64 SHA-256 of the zip. Required, so a new artifact creates a new published version."
  type        = string
  default     = null
}

variable "lambda_memory_mb" {
  type    = number
  default = 1024
}

variable "lambda_timeout_seconds" {
  type    = number
  default = 30
}

variable "lambda_reserved_concurrency" {
  description = "Abuse and cost cap. Null leaves it unreserved (the account unreserved pool must stay >= 10)."
  type        = number
  default     = null
}

variable "account_status_clock_skew_seconds" {
  description = "PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS. The app has no default and fails at startup if unset, so the value is a required Owner decision when enabled."
  type        = number
  default     = null
  # The contract states no upper bound. 0..300 is a conservative Draft guard (RPL-446); confirm against the in-force contract.
  validation {
    condition     = var.account_status_clock_skew_seconds == null ? true : (var.account_status_clock_skew_seconds >= 0 && var.account_status_clock_skew_seconds <= 300)
    error_message = "account_status_clock_skew_seconds must be between 0 and 300 seconds."
  }
}

variable "extra_environment" {
  description = "Additional NON-secret environment variables. EXACT allow-list of keys; the list is currently EMPTY because no extra key is needed (the required keys are set by this root). Spring relaxed binding makes pattern-based allow or deny lists bypassable, so a needed key must be added to the exact list in this validation in a reviewed change. Values are fixed into the SnapStart snapshot. Secrets stay in Secrets Manager."
  type        = map(string)
  default     = {}
  validation {
    # Exact key list, no regex. Empty on purpose.
    condition     = alltrue([for k in keys(var.extra_environment) : contains(tolist([]), k)])
    error_message = "extra_environment accepts only keys from the exact allow-list, which is empty. Add a needed key to the list in variables.tf through a reviewed change."
  }
  validation {
    condition     = alltrue([for v in values(var.extra_environment) : !can(regex("(?i)(://[^/@\\s]*@|[?&](token|key|secret|password|sig|signature|access_token)=)", v))])
    error_message = "extra_environment values must not embed credentials (scheme://user:pw@host) or query tokens (?token=, ?key=, ?secret=)."
  }
}

variable "permissions_boundary_arn" {
  description = "Exact dev-boundary policy ARN for the execution role (policy/dev-boundary/<name>). Created by the administrator path, never here (DEC-085). Null attaches none."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}

# ---- API Gateway (existing HTTP API reused)
variable "api_id" {
  description = "ID of the existing DEV HTTP API (devai). Required when enabled. A new integration and routes are added; the API itself is not managed here."
  type        = string
  default     = null
}

variable "api_route_keys" {
  description = "Route keys sent to the Lambda. Final Dev AI auth paths follow the in-force contract; the default covers the Dev AI paths present in platform-services PR 107."
  type        = list(string)
  default     = ["ANY /api/v1/auth/dev-ai/{proxy+}"]
  validation {
    condition     = alltrue([for r in var.api_route_keys : can(regex("^(ANY|GET|POST|PUT|PATCH|DELETE) /api/v1/auth/dev-ai/", r))])
    error_message = "Route keys must stay under /api/v1/auth/dev-ai/ (Finance, Carelog and MCP session routes are not touched)."
  }
}

variable "frontend_origins" {
  description = "Approved FE origins (https only). Real values are UNKNOWN here. API-level CORS belongs to the shared API owner and the app; this list is exposed as an output for that step and is never a wildcard."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for o in var.frontend_origins : can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?$", o))])
    error_message = "Origins must be exact https origins without path or wildcard."
  }
}

# ---- SES (DEV verified identity only)
variable "ses_identity_arn" {
  description = "ARN of the DEV verified SES identity (existing notify domain/address). Null grants no SES permission (the current code has no SES caller)."
  type        = string
  default     = null
  validation {
    condition     = var.ses_identity_arn == null ? true : can(regex("^arn:aws:ses:[a-z0-9-]+:[0-9]{12}:identity/[^*]+$", var.ses_identity_arn))
    error_message = "ses_identity_arn must be one exact SES identity ARN."
  }
}

variable "ses_from_address" {
  description = "Only this From address may be used (ses:FromAddress condition). Required when ses_identity_arn is set."
  type        = string
  default     = null
}

# ---- Secrets (definitions only; values are set out-of-band)
variable "create_upstash_secret" {
  type    = bool
  default = true
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "identity-lambda"
  }
}
