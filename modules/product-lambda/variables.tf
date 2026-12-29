# One product Lambda behind its own HTTP API (RPL-643). Nothing is created while enabled is false.
# Secret values never enter this module: only exact secret ARNs for read grants. Delivery of values is an Owner gate.

variable "enabled" {
  description = "Create the Lambda, role, alias, log group and API. Off by default: with false the module creates nothing."
  type        = bool
  default     = false
}

variable "product" {
  description = "Product key (finance, carelog). Used to scope secret names (ranikun/dev/<product>/...)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,15}$", var.product))
    error_message = "product must be 2-16 lowercase letters or digits, starting with a letter."
  }
}

variable "name" {
  description = "Function name, also the prefix of the role, log group and HTTP API."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,62}$", var.name))
    error_message = "name must be 3-63 lowercase letters, digits or hyphens."
  }
}

variable "aws_region" {
  type = string
}

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit account ID."
  }
}

variable "runtime" {
  description = "java21 for Finance, java17 for Carelog (measured handler runtimes)."
  type        = string
  validation {
    condition     = contains(["java17", "java21"], var.runtime)
    error_message = "runtime must be java17 or java21."
  }
}

variable "handler" {
  description = "StreamLambdaHandler::handleRequest. API Gateway payload 1.0 (REST proxy) events only."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z_][A-Za-z0-9_]*)*::handleRequest$", var.handler))
    error_message = "handler must be a Java class path ending in ::handleRequest."
  }
}

variable "artifact_s3_bucket" {
  description = "S3 bucket holding the function zip. Zips go through S3 (Finance zip is about 72 MB, above the direct-upload limit)."
  type        = string
}

variable "artifact_s3_key" {
  type = string
  validation {
    condition     = can(regex("^[A-Za-z0-9!_.*'()/-]+\\.zip$", var.artifact_s3_key))
    error_message = "artifact_s3_key must be an S3 key ending in .zip."
  }
}

variable "artifact_source_code_hash" {
  description = "Base64 SHA-256 of the zip, used at the first creation only. After that the release tool owns the code (ignore_changes on the function)."
  type        = string
}

variable "memory_mb" {
  description = "RPL-536 measured value is 1024."
  type        = number
  default     = 1024
  validation {
    condition     = var.memory_mb >= 512 && var.memory_mb <= 3008
    error_message = "memory_mb must be between 512 and 3008."
  }
}

variable "timeout_seconds" {
  description = "Kept under the 30 second HTTP API integration limit."
  type        = number
  default     = 29
  validation {
    condition     = var.timeout_seconds >= 1 && var.timeout_seconds <= 29
    error_message = "timeout_seconds must be between 1 and 29 (HTTP API integration limit is 30 seconds)."
  }
}

variable "snap_start" {
  description = "SnapStart is on by default for the Java runtimes this module accepts (Owner direction, RPL-647). Turn it off only with snap_start_disabled_reason."
  type        = bool
  default     = true
  nullable    = false
}

variable "snap_start_disabled_reason" {
  description = "Required and non-blank when snap_start is false: a short reason (for example, init-time secret reads or DB connections). Must be null when snap_start is true."
  type        = string
  default     = null

  validation {
    condition     = var.snap_start ? var.snap_start_disabled_reason == null : try(trimspace(var.snap_start_disabled_reason), "") != ""
    error_message = "snap_start = true must leave snap_start_disabled_reason null. snap_start = false needs a non-blank reason."
  }
}

variable "alias_version" {
  description = "Function version the live alias points to at creation only. Null means the latest published version. After creation the release tool owns the alias (ignore_changes), so changing this later does not move it; roll back with the release tool."
  type        = string
  default     = null
}

variable "environment" {
  description = "Non-secret environment variables. Every key must be on environment_allowed_keys (checked on the function). Values with URL credentials or a JDBC password= are rejected."
  type        = map(string)
  default     = {}
  validation {
    condition     = alltrue([for k in keys(var.environment) : !can(regex("(?i)(secret|passw|pwd|private_key|signing_key|credential|api_key|(^|_)key$)", k))])
    error_message = "environment names must not look like secrets. Names are checked here; values are not shown."
  }
  validation {
    condition     = alltrue([for v in values(var.environment) : !can(regex("://[^/\\s@]*:[^/\\s@]+@", v)) && !can(regex("(?i)(password|pwd)=", v))])
    error_message = "An environment value contains credentials (URL user:password@ or JDBC password=). Values are not shown. Read secrets through secret_arns, never as environment values."
  }
}

variable "environment_allowed_keys" {
  description = "Exact environment variable names this product may set. Non-secret names only. The product root sets this list; every key in environment must be on it."
  type        = set(string)
  default     = []
}

variable "permissions_boundary_arn" {
  description = "Exact dev-boundary policy ARN (policy/dev-boundary/<name>) that caps the execution role. Created by the administrator path, never here."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}

variable "reserved_concurrency" {
  description = "Reserved concurrent executions. Required. For PostgreSQL the module checks reserved_concurrency x db_pool_size <= db_connection_limit."
  type        = number
  validation {
    condition     = var.reserved_concurrency >= 1 && var.reserved_concurrency <= 1000
    error_message = "reserved_concurrency must be between 1 and 1000 (0 would throttle every request)."
  }
}

variable "db_type" {
  description = "none, postgresql (intermediate step on Aurora) or dynamodb (later step)."
  type        = string
  default     = "none"
  validation {
    condition     = contains(["none", "postgresql", "dynamodb"], var.db_type)
    error_message = "db_type must be none, postgresql or dynamodb."
  }
}

variable "db_connection_limit" {
  description = "Connection budget the Owner approves for this product on Aurora. Required when db_type is postgresql. Not used for dynamodb."
  type        = number
  default     = null
  validation {
    condition     = var.db_connection_limit == null ? true : (var.db_connection_limit >= 1 && var.db_connection_limit <= 10000)
    error_message = "db_connection_limit must be null or between 1 and 10000."
  }
}

variable "db_pool_size" {
  description = "Hikari maximum pool size per Lambda execution environment. Required for postgresql. Passed to the app as SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE. Must match the app setting (UNKNOWN until checked)."
  type        = number
  default     = null
  validation {
    condition     = var.db_pool_size == null ? true : (var.db_pool_size >= 1 && var.db_pool_size <= 10)
    error_message = "db_pool_size must be null or between 1 and 10."
  }
  validation {
    # A whole number: the pool budget formula (reserved_concurrency x db_pool_size) is about connections.
    condition     = var.db_pool_size == null ? true : floor(var.db_pool_size) == var.db_pool_size
    error_message = "db_pool_size must be a whole number."
  }
}

# Location map for protected values: Spring property name -> Secrets Manager ARN, or ARN#<JSON key>. It holds
# locations only, never values. The app reads it at startup and stops if any entry cannot be read.
variable "protected_value_refs" {
  description = "APP_PROTECTED_VALUE_REFS content. Keys are Spring property names; values are exact secret ARNs (optionally #<json key>). Each ARN must also be in secret_arns."
  type        = map(string)
  default     = {}
  validation {
    condition     = alltrue([for k in keys(var.protected_value_refs) : can(regex("^[a-z][A-Za-z0-9_.-]*$", k))])
    error_message = "Protected value property names must look like Spring property names (letters, digits, _, ., -)."
  }
  validation {
    # Names that change the DB connection (datasource, Hikari, JDBC, driver, URL, host, port, SSL, schema, type,
    # username) are never protected values. Matching ignores case and the . - _ separators. Password names stay allowed.
    condition = alltrue([for k in keys(var.protected_value_refs) :
      can(regex("password$", lower(replace(replace(replace(k, ".", ""), "-", ""), "_", "")))) ||
      !can(regex("datasource|hikari|jdbc|driver|url|host|port|sslmode|sslrootcert|currentschema|applicationname|dbtype|type|username", lower(replace(replace(replace(k, ".", ""), "-", ""), "_", ""))))
    ])
    error_message = "A protected value name must not change the DB connection (datasource, Hikari, JDBC, driver, URL, host, port, SSL, schema, type, username). Only password attribute names are allowed. Names are not shown as values."
  }
  validation {
    # Two forms: an exact Secrets Manager secret ARN with an optional #<json key>, or an exact SSM parameter ARN
    # (no #key). Ownership (account, region, product path) is checked on the policy resource.
    condition     = alltrue([for r in values(var.protected_value_refs) : can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+(#[A-Za-z0-9_.-]+)?$", r)) || can(regex("^arn:aws:ssm:[a-z0-9-]+:[0-9]{12}:parameter/ranikun/[a-z0-9]+/[a-z0-9]+/[A-Za-z0-9/_.-]+$", r))])
    error_message = "Each protected value must be an exact Secrets Manager ARN (optional #<json key>) or an exact SSM parameter ARN under parameter/ranikun/<env>/<product>/ (no #key). No wildcards."
  }
  validation {
    condition     = alltrue([for r in values(var.protected_value_refs) : !strcontains(r, "..") && !strcontains(r, "//")])
    error_message = "Protected value locations must not contain .. or //."
  }
}

variable "secret_kms_key_arn" {
  description = "Customer-managed KMS key that encrypts the product secrets, if any. Null when the AWS-managed key is used (no grant needed). When set, the role gets kms:Decrypt on this exact key only, through Secrets Manager."
  type        = string
  default     = null
  validation {
    condition     = var.secret_kms_key_arn == null ? true : can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]{36}$", var.secret_kms_key_arn))
    error_message = "secret_kms_key_arn must be null or an exact KMS key ARN (key/<uuid>, no alias, no wildcard)."
  }
}

variable "secret_arns" {
  description = "Exact Secrets Manager ARNs this product may read (GetSecretValue only). Names must start with ranikun/dev/<product>/. No wildcards."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.secret_arns : can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[^*]+$", a))])
    error_message = "Each secret ARN must be an exact Secrets Manager secret ARN without wildcards."
  }
  validation {
    condition     = alltrue([for a in var.secret_arns : !strcontains(a, "?") && !strcontains(a, "*") && !strcontains(a, "..") && !strcontains(a, "//")])
    error_message = "Secret ARNs must not contain ?, *, .. or //."
  }
}

variable "secret_delivery_ready" {
  description = "Owner confirms how secret values reach the runtime (today the handler reads env vars, which is unresolved). Must be true before enabled = true."
  type        = bool
  default     = false
}

variable "dynamodb_table_arns" {
  description = "Exact DynamoDB table ARNs for the later DynamoDB step (GetItem, PutItem, UpdateItem, Query). Empty now."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.dynamodb_table_arns : can(regex("^arn:aws:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]+$", a))])
    error_message = "Each DynamoDB ARN must be an exact table ARN (no index or wildcard)."
  }
  validation {
    condition     = alltrue([for a in var.dynamodb_table_arns : !strcontains(a, "?") && !strcontains(a, "*") && !strcontains(a, "..") && !strcontains(a, "//")])
    error_message = "DynamoDB ARNs must not contain ?, *, .. or //."
  }
}

variable "route_path_prefix" {
  description = "Path prefix every route must start with, as the Gateway forwards it upstream. Finance: /finance/ (Gateway strips /api). Carelog: /api/v1/ (Gateway passes /api/** through). Pinned by the product root."
  type        = string
  validation {
    condition     = can(regex("^/[a-z0-9]+(/[a-z0-9]+)*/$", var.route_path_prefix))
    error_message = "route_path_prefix must look like /finance/ or /api/v1/ (lowercase segments, leading and trailing slash)."
  }
}

variable "route_keys" {
  description = "Exact route keys, for example GET /finance/journals/{journalId}. A segment is a literal or one whole {name} variable. No ANY, $default, {proxy+}, *, .., empty segments or trailing slash. The prefix and the internal segment are checked on the function (route_path_prefix)."
  type        = set(string)
  validation {
    condition     = length(var.route_keys) > 0
    error_message = "route_keys must list at least one exact route."
  }
  validation {
    condition     = alltrue([for k in var.route_keys : can(regex("^(GET|POST|PUT|PATCH|DELETE|OPTIONS) /([A-Za-z0-9_.-]+|\\{[A-Za-z_][A-Za-z0-9_]*\\})(/([A-Za-z0-9_.-]+|\\{[A-Za-z_][A-Za-z0-9_]*\\}))*$", k))])
    error_message = "Each route key must be 'METHOD /path' with METHOD in GET, POST, PUT, PATCH, DELETE, OPTIONS. A segment is a literal or one whole {name}. No {proxy+}, ANY, $default, *, empty segments or trailing slash."
  }
  validation {
    condition     = alltrue([for k in var.route_keys : !strcontains(k, "..") && !can(regex("/\\.(/|$)", k))])
    error_message = "Route keys must not contain .. or a . segment."
  }
}

variable "gateway_role_arn" {
  description = "Gateway execution role ARN. Used only to shape the invoke policy output. The policy is NOT attached here."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,._/-]+$", var.gateway_role_arn))
    error_message = "gateway_role_arn must be an IAM role ARN."
  }
}

variable "vpc_subnet_ids" {
  description = "Empty means non-VPC. Setting subnets needs vpc_execution_policy_arn and security groups. No NAT is created."
  type        = set(string)
  default     = []
}

variable "vpc_security_group_ids" {
  type    = set(string)
  default = []
}

variable "ipv6_egress_enabled" {
  description = "Off by default. On: function VPC IPv6 outbound (ipv6_allowed_for_dual_stack) and AWS_USE_DUALSTACK_ENDPOINT=true, which applies to every SDK call. Needs vpc_subnet_ids, and every attached subnet must be dual-stack (shared root switch). The function security group is not created here: it needs an IPv6 443 egress rule (docs/product-lambda.md section 12)."
  type        = bool
  default     = false
}

variable "vpc_execution_policy_arn" {
  description = "Managed policy for VPC ENI permissions (for example AWSLambdaVPCAccessExecutionRole). Its wildcard resources are AWS-managed, so it is an Owner-approved attachment, not written here."
  type        = string
  default     = null
  validation {
    condition     = var.vpc_execution_policy_arn == null ? true : can(regex("^arn:aws:iam::(aws|[0-9]{12}):policy/[A-Za-z0-9/_+=,.@-]+$", var.vpc_execution_policy_arn))
    error_message = "vpc_execution_policy_arn must be null or an IAM managed policy ARN."
  }
}

variable "log_retention_days" {
  type    = number
  default = 30
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a value CloudWatch Logs accepts."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
