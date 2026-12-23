# Carelog product Lambda (RPL-643). enabled = false (default) creates nothing. Owner values have no defaults.

variable "enabled" {
  description = "Turn the Carelog Lambda on. Off by default. Owner approval and the secret delivery check are required before true."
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

variable "artifact_s3_bucket" {
  description = "S3 bucket of the Carelog zip (must go through S3)."
  type        = string
}

variable "artifact_s3_key" {
  type = string
}

variable "artifact_source_code_hash" {
  description = "Base64 SHA-256 of the Carelog zip."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN capping the Carelog Lambda role. No Carelog boundary exists yet: the Owner must create or name one first."
  type        = string
}

variable "reserved_concurrency" {
  description = "Owner cap. Must satisfy 2 x value <= db_connection_limit when db_type is postgresql."
  type        = number
}

variable "db_type" {
  type    = string
  default = "postgresql"
}

variable "db_connection_limit" {
  description = "Aurora connection budget Owner approves for Carelog. Required for postgresql."
  type        = number
  default     = null
}

variable "secret_arns" {
  description = "Exact Carelog secret ARNs (names under ranikun/dev/carelog/). Read grant only."
  type        = set(string)
  default     = []
}

variable "db_pool_size" {
  description = "Hikari max pool size per execution environment. Owner value. Must match the Carelog app setting (UNKNOWN until checked). reserved_concurrency x this <= db_connection_limit."
  type        = number
  default     = null
}

variable "protected_value_refs" {
  description = "Location map (Spring property name -> secret ARN or ARN#json-key). Locations only, never values. Each ARN must also be in secret_arns."
  type        = map(string)
  default     = {}
}

variable "secret_kms_key_arn" {
  description = "Customer-managed KMS key for the Carelog secrets, or null for the AWS-managed key."
  type        = string
  default     = null
}

variable "secret_delivery_ready" {
  description = "Set true only after the Owner confirms how secret values reach the runtime."
  type        = bool
  default     = false
}

variable "route_keys" {
  description = "Exact Carelog route keys under /api/v1/ as the Gateway forwards them (Gateway passes /api/** through). Example: GET /api/v1/relations/{relationPublicId}/journals/{journalPublicId}. Owner-reviewed list."
  type        = set(string)
}

variable "gateway_role_arn" {
  description = "Gateway execution role ARN, used only to build the invoke policy output."
  type        = string
}

variable "vpc_subnet_ids" {
  description = "Private subnets for Aurora access. Empty keeps the function non-VPC (then it cannot reach Aurora)."
  type        = set(string)
  default     = []
}

variable "vpc_security_group_ids" {
  type    = set(string)
  default = []
}

variable "vpc_execution_policy_arn" {
  description = "Owner-approved managed ENI policy. Required when vpc_subnet_ids is set."
  type        = string
  default     = null
}

variable "snap_start" {
  description = "SnapStart stays off unless the Owner reviews the snapshot secret exposure."
  type        = bool
  default     = false
}

variable "alias_version" {
  description = "Pin the live alias to an older version to roll back. Null = latest."
  type        = string
  default     = null
}

variable "environment" {
  type    = map(string)
  default = {}
  # DB connection contract: verify-full with the RDS CA path, as query parameters. Value is never shown in errors.
  validation {
    # Structure, not substring: one '?', query split on '&', key compared case-insensitively, each of sslmode and
    # sslrootcert exactly once with the exact value, and no bypass key (ssl, sslfactory, sslfactoryarg, sslhostnameverifier).
    condition = !contains(keys(var.environment), "SPRING_DATASOURCE_URL") || (
      length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) == 2 &&
      length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if lower(split("=", p)[0]) == "sslmode"]) == 1 &&
      length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if lower(split("=", p)[0]) == "sslmode" && join("=", slice(split("=", p), 1, length(split("=", p)))) == "verify-full"]) == 1 &&
      length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if lower(split("=", p)[0]) == "sslrootcert"]) == 1 &&
      length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if lower(split("=", p)[0]) == "sslrootcert" && join("=", slice(split("=", p), 1, length(split("=", p)))) == "/var/task/rds-ca.pem"]) == 1 &&
      length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if contains(["ssl", "sslfactory", "sslfactoryarg", "sslhostnameverifier"], lower(split("=", p)[0]))]) == 0
    )
    error_message = "SPRING_DATASOURCE_URL must have one '?', exactly one sslmode=verify-full and one sslrootcert=/var/task/rds-ca.pem query parameter, and no other ssl parameter (ssl, sslfactory, sslfactoryarg, sslhostnameverifier). The value is not shown."
  }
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
    Service     = "carelog-lambda"
  }
}
