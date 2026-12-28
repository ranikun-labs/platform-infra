# ECS execution role ceilings for SSM parameter reads (RPL-636). Kept in their own file so the existing variables.tf stays
# unchanged (open PRs edit this folder). Consumed by ecs-execution.tf only.

variable "ecs_execution_boundary_enabled" {
  description = "Create the three ECS execution role ceilings (gateway, core, carelog-api) for SSM parameter reads (RPL-636). Off by default: nothing is created. A ceiling only limits what a role may be granted and grants nothing. Administrator local apply, after Owner approval. The carelog migrate role keeps its own ceiling (dev-carelog-migrate-execution) and is out of scope here."
  type        = bool
  default     = false
}

# Names and exact ARNs only. Secret values never belong in this file or in tfvars committed to git.
variable "ecs_execution_boundary_inputs" {
  description = "Per-service inputs for the ECS execution ceilings. Keys: carelog (carelog-api), core, gateway. finance and migrate are out of scope. Required when the switch is on: gateway needs at least one additional ECR repository (its sidecar image repository; it must match the image in the live task definition, and may be the app repository itself). core and carelog may list the trust-init and tls-proxy repositories, or leave the list empty when those features are off; a feature that is on needs its repository listed. Every key needs at least one SSM parameter name. Secret values are never given here."
  type = map(object({
    ecr_repository_name             = string
    additional_ecr_repository_names = set(string)
    log_group_name                  = string
    old_secret_arns                 = set(string)
    ssm_parameter_names             = set(string)
    ssm_kms_key_arn                 = optional(string)
    secretsmanager_kms_key_arns     = optional(set(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue([for k in keys(var.ecs_execution_boundary_inputs) : contains(["carelog", "core", "gateway"], k)])
    error_message = "Keys must be carelog, core or gateway. finance and migrate are out of scope (migrate has its own ceiling)."
  }

  # The service's own app repository, same as the release roots (local.services and the carelog root).
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : v.ecr_repository_name == lookup({
      carelog = "ranikun/carelog/api"
      core    = "ranikun/platform/core"
      gateway = "ranikun/platform/gateway"
    }, k, "")])
    error_message = "ecr_repository_name must be the service's own app repository (carelog: ranikun/carelog/api, core: ranikun/platform/core, gateway: ranikun/platform/gateway)."
  }

  # Module-required extra repositories (sidecar, trust-init, tls-proxy). Repository names are not pinned in the repo, so the
  # check is format plus refusal of wildcards, Finance repositories and the other services' app repositories.
  validation {
    condition     = alltrue([for k, v in var.ecs_execution_boundary_inputs : k != "gateway" || length(v.additional_ecr_repository_names) > 0])
    error_message = "The gateway ceiling needs at least one additional ECR repository (its sidecar image; match the live task definition). An empty list would cut off the required sidecar."
  }

  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : alltrue([for n in v.additional_ecr_repository_names :
      can(regex("^[a-z0-9][a-z0-9._-]*(/[a-z0-9][a-z0-9._-]*)*$", n)) &&
      !can(regex("^ranikun/finance(/|$)", n)) &&
      !contains([for s, app in { carelog = "ranikun/carelog/api", core = "ranikun/platform/core", gateway = "ranikun/platform/gateway" } : app if s != k], n)
    ])])
    error_message = "Additional ECR names must be plain repository names (no wildcard, no ARN), must not be a Finance repository, and must not be another service's app repository. The key's own app repository is allowed (the gateway sidecar shares ranikun/platform/gateway)."
  }

  # Log groups. Core and gateway names are fixed by the platform root (release/platform/variables.tf requires
  # name_prefix = ranikun-platform-dev, and the module names the group /ecs/<name_prefix>-<service>).
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : v.log_group_name == lookup({
      core    = "/ecs/ranikun-platform-dev-core"
      gateway = "/ecs/ranikun-platform-dev-gateway"
      carelog = "/ecs/ranikun-carelog-dev-api"
    }, k, "") || (k == "carelog" && can(regex("^/ecs/[A-Za-z0-9._-]+$", v.log_group_name)) && !strcontains(v.log_group_name, "migrate"))])
    error_message = "log_group_name must be /ecs/ranikun-platform-dev-core (core), /ecs/ranikun-platform-dev-gateway (gateway), or /ecs/<name> for carelog without a migrate name."
  }

  # Exact ARNs: no wildcard, the dev secret namespace only, and the 6-character random suffix pinned.
  validation {
    condition = alltrue([for k, v in var.ecs_execution_boundary_inputs : alltrue([for a in v.old_secret_arns :
      can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:ranikun/dev/[A-Za-z0-9/_.@+=-]+-[A-Za-z0-9]{6}$", a))
    ])])
    error_message = "Each old secret must be an exact Secrets Manager ARN under ranikun/dev/ with its 6-character suffix (no wildcards)."
  }

  validation {
    condition     = alltrue([for v in values(var.ecs_execution_boundary_inputs) : alltrue([for a in v.old_secret_arns : !strcontains(a, "migrate-db")])])
    error_message = "The migrate-db secret belongs to the migrate ceiling only. It must not appear in gateway, core or carelog."
  }

  # SSM names: /ranikun/dev/shared/<name> or /ranikun/dev/<own service>/<name>. No wildcard, no "..", no other service,
  # no Finance, and never the shared-db-admin name (its SSM copy is refused; the Secrets Manager copy is handled elsewhere).
  # A parameter read by more than one service must use the shared path (see the runbook table).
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
    condition     = alltrue([for v in values(var.ecs_execution_boundary_inputs) : length(v.ssm_parameter_names) > 0])
    error_message = "Each key needs at least one SSM parameter name when the switch is on."
  }

  validation {
    condition = alltrue([for v in values(var.ecs_execution_boundary_inputs) : v.ssm_kms_key_arn == null ? true :
      can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]{36}$", v.ssm_kms_key_arn))
    ])
    error_message = "ssm_kms_key_arn must be null (default aws/ssm key) or one exact KMS key ARN (key/<uuid>). Aliases and wildcards are rejected."
  }

  validation {
    condition = alltrue([for v in values(var.ecs_execution_boundary_inputs) : alltrue([for a in v.secretsmanager_kms_key_arns :
      can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]{36}$", a))
    ])])
    error_message = "Each secretsmanager_kms_key_arns entry must be an exact KMS key ARN (key/<uuid>). Aliases and wildcards are rejected."
  }
}
