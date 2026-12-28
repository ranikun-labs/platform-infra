# ECS execution role ceilings for SSM parameter reads (RPL-636). Kept in their own file so the existing variables.tf stays
# unchanged (open PRs edit this folder). Consumed by ecs-execution.tf only.

variable "ecs_execution_boundary_enabled" {
  description = "Create the four ECS execution role ceilings (gateway, core, carelog-api, carelog migrate) for SSM parameter reads (RPL-636). Off by default: nothing is created. A ceiling only limits what a role may be granted and grants nothing. Administrator local apply, after Owner approval."
  type        = bool
  default     = false
}

# Names and exact ARNs only. Secret values never belong in this file or in tfvars committed to git.
variable "ecs_execution_boundary_inputs" {
  description = "Per-service inputs for the ECS execution ceilings. Keys: carelog (carelog-api), core, gateway, migrate. finance is out of scope. Required when the switch is on: carelog, core and gateway need at least one SSM parameter name; migrate must have none (the migrate task reads only its Secrets Manager secret)."
  type = map(object({
    ecr_repository_name = string
    log_group_name      = string
    old_secret_arns     = set(string)
    ssm_parameter_names = set(string)
    kms_key_arn         = optional(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for k in keys(var.ecs_execution_boundary_inputs) : contains(["carelog", "core", "gateway", "migrate"], k)])
    error_message = "Keys must be carelog, core, gateway or migrate. finance and other services are out of scope for this boundary."
  }

  # Same ECR repositories as the release roots (local.services and migrate.tf). A typo here would cap a role to the wrong image.
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : v.ecr_repository_name == lookup({
      carelog = "ranikun/carelog/api"
      core    = "ranikun/platform/core"
      gateway = "ranikun/platform/gateway"
      migrate = "ranikun/carelog/api"
    }, k, "")])
    error_message = "ecr_repository_name must be the service's own ECR repository (carelog and migrate: ranikun/carelog/api, core: ranikun/platform/core, gateway: ranikun/platform/gateway)."
  }

  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : can(regex("^/ecs/[A-Za-z0-9._-]+$", v.log_group_name)) && (
      k == "migrate" ? v.log_group_name == "/ecs/dev-carelog-migrate" : !strcontains(v.log_group_name, "migrate")
    )])
    error_message = "log_group_name must be /ecs/<name>. The migrate key uses /ecs/dev-carelog-migrate only; the other keys must not name a migrate log group."
  }

  # Exact ARNs: no wildcard, the dev secret namespace only, and the 6-character random suffix pinned.
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : alltrue([for a in v.old_secret_arns :
      can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:ranikun/dev/[A-Za-z0-9/_.@+=-]+-[A-Za-z0-9]{6}$", a))
    ])])
    error_message = "Each old secret must be an exact Secrets Manager ARN under ranikun/dev/ with its 6-character suffix (no wildcards)."
  }

  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : alltrue([for a in v.old_secret_arns :
      k == "migrate" ? can(regex("secret:ranikun/dev/carelog/migrate-db-[A-Za-z0-9]{6}$", a)) : !strcontains(a, "migrate-db")
    ])])
    error_message = "The migrate key takes only ranikun/dev/carelog/migrate-db. The other keys must not receive the migrate-db secret."
  }

  # SSM names: /ranikun/dev/shared/<name> or /ranikun/dev/<own service>/<name>. No wildcard, no "..", no other service,
  # no Finance, and never the shared-db-admin name (its SSM copy is refused; the Secrets Manager copy is handled elsewhere).
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : alltrue([for n in v.ssm_parameter_names :
      can(regex("^/ranikun/dev/(shared|carelog|core|gateway)/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", n)) &&
      !strcontains(n, "..") &&
      !strcontains(lower(n), "shared-db-admin") &&
      (startswith(n, "/ranikun/dev/shared/") || startswith(n, "/ranikun/dev/${k}/"))
    ])])
    error_message = "Each SSM name must be /ranikun/dev/shared/<name> or /ranikun/dev/<the key's own service>/<name>. No wildcard, no .., no Finance, no shared-db-admin."
  }

  validation {
    condition     = alltrue([for k, v in var.ecs_execution_boundary_inputs : k != "migrate" || length(v.ssm_parameter_names) == 0])
    error_message = "The migrate key must have no SSM parameter names (the migrate task reads no SSM)."
  }

  validation {
    condition = alltrue([for v in values(var.ecs_execution_boundary_inputs) : v.kms_key_arn == null ? true :
      can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]{36}$", v.kms_key_arn))
    ])
    error_message = "kms_key_arn must be null or one exact KMS key ARN (key/<uuid>). Aliases and wildcards are rejected."
  }
}
