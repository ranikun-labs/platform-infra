variable "aws_region" { type = string }

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "oauth_lambda_enabled" {
  description = "Create the OAuth Lambda execution role and its policies. Off by default: with false this root plans no role and no policy. The function itself is created by server/deploy/oauth-lambda-deploy.sh, not here."
  type        = bool
  default     = false
}

# ---- Tables created here (optional, independent of the role switch so switching the role off never plans a destroy).
variable "oauth_state_table_name" {
  description = "OAuth token/grant table (OAUTH_TOKEN_TABLE). Default is the name the deploy script and the app use for OAUTH_CONSENT_TABLE too (one shared table)."
  type        = string
  default     = "dev-platform-oauth-state"
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{3,255}$", var.oauth_state_table_name))
    error_message = "oauth_state_table_name must be a table name (3-255 chars, letters, digits, _ . -)."
  }
}

variable "create_oauth_state_table" {
  description = "Create the OAuth state table with pk, ttl, PITR, deletion protection, grantId-index and uid-index. Off until the Owner approves the apply."
  type        = bool
  default     = false
}

variable "consent_table_name" {
  description = "OAUTH_CONSENT_TABLE. Null (default) means the consent records live in the state table (the app default). Set a different name only after the Owner decides to split (OAUTH-LAMBDA.md A-2)."
  type        = string
  default     = null
  validation {
    condition     = var.consent_table_name == null || can(regex("^[A-Za-z0-9_.-]{3,255}$", var.consent_table_name))
    error_message = "consent_table_name must be a table name (3-255 chars, letters, digits, _ . -)."
  }
}

variable "create_consent_table" {
  description = "Create the separate consent table. Only valid when consent_table_name differs from oauth_state_table_name."
  type        = bool
  default     = false
}

# ---- Existing tables (reused, never created or written beyond the grants below). Names follow the RPL-446 root.
variable "account_status_table_name" {
  description = "Existing account status table (reused, key accountId). OAuth gets GetItem and ConditionCheckItem only. It never writes here."
  type        = string
  default     = "dev-platform-account-status"
}

variable "handoff_table_name" {
  description = "Existing Identity handoff table (reused, key nonceHash). OAuth gets UpdateItem only (one-time consume). Identity keeps the write (PutItem) responsibility."
  type        = string
  default     = "dev-platform-identity-handoff"
}

# ---- Secrets: SSM Parameter names only. The values are created by the Owner out-of-band.
variable "oauth_provider_jwk_param_name" {
  description = "SSM Parameter name for OAUTH_PROVIDER_JWK_PARAM (name only, never the value). Owner value, no default. Required when enabled."
  type        = string
  default     = null
  validation {
    condition     = var.oauth_provider_jwk_param_name == null || can(regex("^/?[A-Za-z0-9_./-]{1,1000}$", var.oauth_provider_jwk_param_name))
    error_message = "SSM Parameter name may contain letters, digits and _ . - / only."
  }
}

variable "oauth_cookie_keys_param_name" {
  description = "SSM Parameter name for OAUTH_COOKIE_KEYS_PARAM (name only). Owner value, no default. Required when enabled."
  type        = string
  default     = null
  validation {
    condition     = var.oauth_cookie_keys_param_name == null || can(regex("^/?[A-Za-z0-9_./-]{1,1000}$", var.oauth_cookie_keys_param_name))
    error_message = "SSM Parameter name may contain letters, digits and _ . - / only."
  }
}

variable "ssm_kms_key_arn" {
  description = "Customer-managed KMS key that encrypts the two SecureString parameters. Null (default) means the AWS managed key alias/aws/ssm, which needs no IAM grant. When set, kms:Decrypt on exactly this key via SSM."
  type        = string
  default     = null
  validation {
    condition     = var.ssm_kms_key_arn == null || can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.ssm_kms_key_arn))
    error_message = "ssm_kms_key_arn must be one exact KMS key ARN."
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

variable "tags" {
  description = "Default tags. The role additionally carries RanikunRuntime=password-dev, which the deploy script requires and which is pinned in this root."
  type        = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "oauth-lambda"
  }
}
