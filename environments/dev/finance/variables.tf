variable "region" { type = string }
variable "aws_account_id" {
  description = "Expected target account; provider rejects any other account."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply a 12-digit AWS account ID."
  }
}
# Supply only the required shared/platform outputs, not their entire state.
variable "shared" {
  type = object({
    vpc_id             = string
    private_subnet_ids = list(string)
    cluster_arn        = string
    namespace_id       = string
  })
}
variable "gateway_security_group_id" { type = string }

# DEV-only trusted-context receiver (dev profile) for the Gateway-routed Finance task. Off by default.
# The secret must be the same secret as platform's dev_dual_auth.finance_trusted_context_secret_arn.
variable "dev_trusted_context" {
  type = object({
    enabled    = bool
    secret_arn = optional(string)
  })
  default     = { enabled = false }
  description = "Enables the trusted-context receiver under the dev profile. Never combine with a prod profile or marker."
  validation {
    condition = !var.dev_trusted_context.enabled || (
      var.dev_trusted_context.secret_arn != null &&
      can(regex("^arn:aws:secretsmanager:[^:]+:[0-9]{12}:secret:[^:]+$", var.dev_trusted_context.secret_arn))
    )
    error_message = "dev_trusted_context requires a Secrets Manager secret ARN (without a JSON-key suffix) when enabled."
  }
}

variable "runtime" {
  type = object({
    image                     = string
    ecr_repository_arn        = string
    container_port            = number
    cpu                       = number
    memory                    = number
    initial_desired_count     = optional(number, 0)
    environment               = map(string)
    secrets                   = map(string)
    execution_secret_arns     = set(string)
    execution_kms_key_arns    = set(string)
    app_policy_json           = optional(string)
    first_task_definition_arn = optional(string)
    health_check = object({
      command      = list(string)
      interval     = number
      timeout      = number
      retries      = number
      start_period = number
    })
    log_retention_days = number
  })
  # New Finance service: DB credentials must come from the app role secret. Reject the RDS managed master secret
  # (rds!cluster-…) in every place a secret ARN can enter: container secrets and execution reads.
  validation {
    condition = !anytrue([for v in concat(values(var.runtime.secrets), tolist(var.runtime.execution_secret_arns)) :
      strcontains(v, "secret:rds!")
    ])
    error_message = "runtime.secrets and runtime.execution_secret_arns must not reference the RDS managed master secret (rds!cluster-…). Use the Finance application DB role secret."
  }
  # Shared DB admin secret. Compared on the base Secrets Manager ARN (ECS valueFrom JSON-key / version selectors such as
  # ":password::" are stripped), so a similar name (…-backup) or another account's ARN cannot match the approved ARN.
  # Accepted only when allow_shared_db_admin_secret = true AND the base ARN equals shared_db_admin_secret_arn exactly.
  validation {
    condition = !anytrue([for b in [for v in concat(values(var.runtime.secrets), tolist(var.runtime.execution_secret_arns)) :
      try(regex("^arn:aws:secretsmanager:[^:]+:[0-9]{12}:secret:[^:]+", v), v)] :
      strcontains(b, "shared-db-admin") && !(var.allow_shared_db_admin_secret && b == var.shared_db_admin_secret_arn)
    ])
    error_message = "runtime.secrets and runtime.execution_secret_arns must not reference the shared DB admin secret (shared-db-admin). DEV-only exception: allow_shared_db_admin_secret = true and shared_db_admin_secret_arn set to the approved DEV ARN. Use the Finance application DB role secret."
  }
}

# DEV-only temporary opt-in for the shared Aurora admin secret (ranikun/dev/shared-db-admin), matching Carelog's current
# DEV wiring. Default false keeps the guard on. Never set in prod: prod must use per-service DB users.
variable "allow_shared_db_admin_secret" {
  description = "DEV-only temporary acceptance of the shared DB admin secret (ranikun/dev/shared-db-admin). Must stay false outside DEV; prod must use per-service DB users."
  type        = bool
  default     = false
}

# The exact base ARN (no JSON-key/version suffix) of the approved DEV shared admin secret. Required when the opt-in is
# true and must be null otherwise, so the opt-in can never be satisfied by a name pattern alone.
variable "shared_db_admin_secret_arn" {
  description = "Exact base Secrets Manager ARN of the approved DEV shared admin secret. Required with allow_shared_db_admin_secret = true; null otherwise."
  type        = string
  default     = null
  validation {
    condition     = var.shared_db_admin_secret_arn == null || can(regex("^arn:aws:secretsmanager:${var.region}:${var.aws_account_id}:secret:ranikun/dev/shared-db-admin-[A-Za-z0-9]{6}$", var.shared_db_admin_secret_arn))
    error_message = "shared_db_admin_secret_arn must be the exact base ARN of ranikun/dev/shared-db-admin in this account and region (no JSON-key or version suffix)."
  }
  validation {
    condition     = var.allow_shared_db_admin_secret ? var.shared_db_admin_secret_arn != null : var.shared_db_admin_secret_arn == null
    error_message = "shared_db_admin_secret_arn is required when allow_shared_db_admin_secret = true and must be null otherwise."
  }
}
variable "tags" {
  type    = map(string)
  default = {}
}

# Roles are created and bound to permission boundaries by the finance-bootstrap root (administrator). This root only
# attaches inline policies to them. Copy the bootstrap outputs here after the bootstrap apply.
variable "finance_roles" {
  type = object({
    execution_role_arn = string
    task_role_arn      = string
  })
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/[^/]+$", var.finance_roles.execution_role_arn))
    error_message = "finance_roles.execution_role_arn must be an IAM role ARN without a path."
  }
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:role/[^/]+$", var.finance_roles.task_role_arn))
    error_message = "finance_roles.task_role_arn must be an IAM role ARN without a path."
  }
}

variable "workload_public_ip" {
  type    = bool
  default = false
}
variable "workload_public_subnet_ids" {
  type    = list(string)
  default = []
  validation {
    condition     = !var.workload_public_ip || length(var.workload_public_subnet_ids) > 0
    error_message = "Public IP tasks require explicit public subnets."
  }
}

# Network and live-preservation inputs for the Finance service. Required (no default): an unset value must not silently
# fall back to a private, IP-less task. DEV has no NAT and no VPC endpoints, so tasks in the IGW-backed subnets need a
# public IP to reach ECR, Secrets Manager and CloudWatch Logs. Same policy as the live core and carelog services.
variable "preserve" {
  description = "Finance network and preservation inputs. assign_public_ip is required and must be true in DEV (IGW-only subnets, no NAT or endpoints)."
  type = object({
    assign_public_ip                      = bool
    execution_permissions_boundary_arn    = optional(string)
    task_permissions_boundary_arn         = optional(string)
    assume_role_source_conditions         = optional(bool, false)
    service_discovery_custom_health_check = optional(bool, true)
  })
  validation {
    condition     = var.preserve.assign_public_ip == true
    error_message = "preserve.assign_public_ip must be true in DEV: the Finance subnets have an IGW route and no NAT or VPC endpoints, so a task without a public IP cannot pull its image or reach Secrets Manager and Logs."
  }
  # Same IAM contract as the live core and carelog roles: boundary attached, confused-deputy trust conditions on.
  validation {
    condition     = var.preserve.execution_permissions_boundary_arn != null && var.preserve.task_permissions_boundary_arn != null && var.preserve.assume_role_source_conditions == true
    error_message = "Finance roles must attach the DEV permission boundaries and aws:SourceAccount/SourceArn trust conditions (assume_role_source_conditions = true), matching the live core and carelog roles. The boundary policies must already exist."
  }
  validation {
    condition = alltrue([for a in [
      var.preserve.execution_permissions_boundary_arn, var.preserve.task_permissions_boundary_arn,
    ] : a == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", a))])
    error_message = "Permissions boundaries must be IAM policy ARNs."
  }
}

variable "finance_discovery_service_arn" {
  description = "Exact ARN of the administrator-owned Finance Cloud Map service in the shared namespace."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:servicediscovery:${var.region}:${var.aws_account_id}:service/srv-[a-z0-9]+$", var.finance_discovery_service_arn))
    error_message = "Supply the exact Finance Cloud Map service ARN in the configured account and region."
  }
}

variable "secret_scope" {
  description = "Optional ECS secret scope (modules/ecs-service, RPL-649). Null keeps the current plan. Set only with Owner-approved values."
  type = object({
    account_id        = string
    region            = string
    environment       = string
    service           = string
    shared_exceptions = optional(map(string), {})
  })
  default = null
}

