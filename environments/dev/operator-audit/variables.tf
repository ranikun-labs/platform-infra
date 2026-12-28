variable "aws_region" {
  description = "Region of the DevAI tables and functions. The access trail records this region only."
  type        = string
  validation {
    condition     = var.aws_region == "ap-northeast-2"
    error_message = "aws_region must be ap-northeast-2: a trail elsewhere would not see the DevAI tables."
  }
}

variable "aws_account_id" {
  description = "Provider guard only (allowed_account_ids). ARNs are built from the account the credentials really belong to."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "operator_audit_enabled" {
  description = "Create the two trails and their buckets. Default false: this root plans nothing. Turning it back off fails on purpose (prevent_destroy)."
  type        = bool
  default     = false
  nullable    = false
}

variable "log_reader_role_name" {
  description = "Name (not ARN) of the one IAM role allowed to read the log files. Required when operator_audit_enabled is true. Owner value: do not commit it."
  type        = string
  default     = null
  validation {
    condition     = var.log_reader_role_name == null ? !var.operator_audit_enabled : can(regex("^[A-Za-z0-9_+=,.@-]{1,64}$", var.log_reader_role_name))
    error_message = "log_reader_role_name must be one exact role name (no ARN, path or wildcard) and is required when operator_audit_enabled is true."
  }
}

variable "access_logging_enabled" {
  description = "Set false to pause the access trail. Files already stored are kept."
  type        = bool
  default     = true
  nullable    = false
}

variable "permission_logging_enabled" {
  description = "Set false to pause the permission trail. Files already stored are kept."
  type        = bool
  default     = true
  nullable    = false
}

variable "record_direct_invocations" {
  description = "Record people calling the service functions directly. Set false if normal API traffic turns out to be recorded as well."
  type        = bool
  default     = true
  nullable    = false
}

variable "include_document_hub" {
  description = "Also record the document hub function and its execution role. Default false: the root does not look up the hub role. Turn on only after the hub role exists in DEV."
  type        = bool
  default     = false
  nullable    = false
}

variable "include_withdrawal_check" {
  description = "Also record the withdrawal check function and its execution role. Default false: the root does not look up that role. Turn on only after the role exists in DEV."
  type        = bool
  default     = false
  nullable    = false
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "operator-audit"
  }
}
