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
  description = "Exact policy/dev-boundary/<name> ARN capping the Carelog Lambda role. Candidate: environments/dev/release-boundaries/lambda-exec-boundary.tf (lambda_exec_boundaries carelog). Apply it first after confirming ranikun-carelog-dev-execution is not already in AWS."
  type        = string
}

variable "reserved_concurrency" {
  description = "Owner cap. Must satisfy reserved_concurrency x db_pool_size <= db_connection_limit when db_type is postgresql."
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

variable "ipv6_egress_enabled" {
  description = "Off by default. On: VPC IPv6 outbound and AWS_USE_DUALSTACK_ENDPOINT=true for this product (module switch, docs/product-lambda.md section 12). Needs vpc_subnet_ids and dual-stack subnets."
  type        = bool
  default     = false
}

variable "vpc_execution_policy_arn" {
  description = "Owner-approved managed ENI policy. Required when vpc_subnet_ids is set."
  type        = string
  default     = null
}

variable "snap_start" {
  description = "SnapStart for this function. Off with a recorded reason (RPL-647)."
  type        = bool
  default     = false
}

variable "snap_start_disabled_reason" {
  description = "Why SnapStart is off for this function (RPL-647). Required while snap_start is false."
  type        = string
  default     = "Init builds the whole Spring context in a static block, with the DB datasource and the internal secret setting (StreamLambdaHandler.java:33-45, application-lambda.yml:15,45). A snapshot could keep them. Off until the Owner reviews it."
}

variable "alias_version" {
  description = "Live alias version at creation only (later changes do not move the alias; the release tool moves it). Null = latest."
  type        = string
  default     = null
}

variable "environment" {
  type    = map(string)
  default = {}
  # DB connection contract: verify-full with the RDS CA path, as query parameters. Value is never shown in errors.
  validation {
    # Allowlist, not denylist. Address: jdbc:postgresql://<one host>[:port]/<db>?<query>, host and db names [A-Za-z0-9._-].
    # Query items: only the six exact (case-sensitive) keys below, each at most once, values [A-Za-z0-9._/-].
    # sslmode=verify-full and sslrootcert=/var/task/rds-ca.pem are required. Rejects encoding, spaces, ';', '#', repeats, unknown keys.
    condition = !contains(keys(var.environment), "SPRING_DATASOURCE_URL") || (
      can(regex("^jdbc:postgresql://[A-Za-z0-9._-]+(:[0-9]{1,5})?/[A-Za-z0-9._-]+\\?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) &&
      length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) == 2 &&
      alltrue([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : can(regex("^(sslmode|sslrootcert|connectTimeout|socketTimeout|ApplicationName|currentSchema)=[A-Za-z0-9._/-]+$", p))]) &&
      alltrue([for k in ["sslmode", "sslrootcert", "connectTimeout", "socketTimeout", "ApplicationName", "currentSchema"] : length([for p in split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]) : p if startswith(p, "${k}=")]) <= 1]) &&
      contains(split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]), "sslmode=verify-full") &&
      contains(split("&", split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))[length(split("?", lookup(var.environment, "SPRING_DATASOURCE_URL", ""))) - 1]), "sslrootcert=/var/task/rds-ca.pem")
    )
    error_message = "SPRING_DATASOURCE_URL must be jdbc:postgresql://<host>[:port]/<db>?<query> with one host. The query may use only sslmode, sslrootcert, connectTimeout, socketTimeout, ApplicationName, currentSchema (each at most once), with sslmode=verify-full and sslrootcert=/var/task/rds-ca.pem required. The value is not shown."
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
