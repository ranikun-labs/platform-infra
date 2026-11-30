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
  # New Finance service: DB credentials must come from the app role secret. Reject the shared admin secret and the RDS
  # managed master secret (rds!cluster-…) in every place a secret ARN can enter: container secrets and execution reads.
  validation {
    condition = !anytrue([for v in concat(values(var.runtime.secrets), tolist(var.runtime.execution_secret_arns)) :
      strcontains(v, "shared-db-admin") || strcontains(v, "secret:rds!")
    ])
    error_message = "runtime.secrets and runtime.execution_secret_arns must not reference the shared DB admin secret (shared-db-admin) or the RDS managed master secret (rds!cluster-…). Use the Finance application DB role secret."
  }
}
variable "tags" {
  type    = map(string)
  default = {}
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

# Candidate IaC (permission-candidates.tf). Off by default: nothing is created. Enabling requires Owner approval.
variable "permission_candidates" {
  description = "Finance permission boundaries and the infra apply role (candidate). enabled = false creates nothing."
  type = object({
    enabled                  = bool
    github_oidc_provider_arn = optional(string)
    apply_oidc_subject       = optional(string)
  })
  default = { enabled = false }
  validation {
    condition = !var.permission_candidates.enabled || (
      can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/.+$", coalesce(var.permission_candidates.github_oidc_provider_arn, "")))
    )
    error_message = "permission_candidates.enabled requires github_oidc_provider_arn (an IAM OIDC provider ARN)."
  }
  validation {
    condition = !var.permission_candidates.enabled || (
      can(regex("^repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+:environment:[a-z0-9-]+$", coalesce(var.permission_candidates.apply_oidc_subject, "")))
    )
    error_message = "apply_oidc_subject must be one exact environment subject, repo:<owner>/<repo>:environment:<name>. No wildcards."
  }
}
