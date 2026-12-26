locals {
  # Trusted-context receiver: only under DEV. FINANCE_TRUSTED_CONTEXT_SERVICE_SECRET is the placeholder read by
  # application-dev.yml (finance.auth.trusted-context.service-secret); the Gateway injects the matching caller value.
  # SPRING_FLYWAY_ENABLED=false is forced only on this DEV path. Default plans pass runtime.environment through
  # unchanged, so the release gate's explicit-false requirement must be met by runtime.environment itself.
  dev_trusted_context_env = var.dev_trusted_context.enabled ? {
    SPRING_PROFILES_ACTIVE      = "dev"
    FINANCE_AUTH_MODE           = "trusted-context"
    FINANCE_METRICS_ENVIRONMENT = "dev"
    SPRING_FLYWAY_ENABLED       = "false"
  } : {}
  dev_trusted_context_secrets = var.dev_trusted_context.enabled ? {
    FINANCE_TRUSTED_CONTEXT_SERVICE_SECRET = var.dev_trusted_context.secret_arn
  } : {}

  # RPL-437: Aurora Serverless v2 wakes from 0 ACU in about 15s, so the first pool connection can fail. Hikari keeps
  # retrying pool initialization for up to 60s (default 1ms). Same DEV opt-in as above, so the default plan stays a
  # runtime.environment pass-through; an operator value in runtime.environment always wins. Flyway is disabled on
  # this DEV path, so only the Hikari wait is needed.
  db_startup_env = var.dev_trusted_context.enabled ? {
    for k, v in { SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT = "60000" } : k => v
    if !contains(keys(var.runtime.environment), k)
  } : {}

  container_environment    = merge(var.runtime.environment, local.dev_trusted_context_env, local.db_startup_env)
  container_secrets        = merge(var.runtime.secrets, local.dev_trusted_context_secrets)
  container_execution_arns = setunion(var.runtime.execution_secret_arns, toset(values(local.dev_trusted_context_secrets)))
}

module "naming" {
  source = "../../../modules/finance-naming"
}

data "aws_service_discovery_service" "finance" {
  name         = module.naming.service_name
  namespace_id = var.shared.namespace_id
}

module "service" {
  source                                = "../../../modules/ecs-service"
  secret_scope                          = var.secret_scope
  region                                = var.region
  name                                  = module.naming.service_name
  existing_discovery_service_arn        = var.finance_discovery_service_arn
  existing_execution_role_arn           = var.finance_roles.execution_role_arn
  existing_task_role_arn                = var.finance_roles.task_role_arn
  cluster_arn                           = var.shared.cluster_arn
  vpc_id                                = var.shared.vpc_id
  private_subnet_ids                    = var.workload_public_ip ? var.workload_public_subnet_ids : var.shared.private_subnet_ids
  assign_public_ip                      = var.workload_public_ip || var.preserve.assign_public_ip
  execution_permissions_boundary_arn    = var.preserve.execution_permissions_boundary_arn
  task_permissions_boundary_arn         = var.preserve.task_permissions_boundary_arn
  assume_role_source_conditions         = var.preserve.assume_role_source_conditions
  service_discovery_custom_health_check = var.preserve.service_discovery_custom_health_check
  namespace_id                          = var.shared.namespace_id
  image                                 = var.runtime.image
  ecr_repository_arn                    = var.runtime.ecr_repository_arn
  container_port                        = var.runtime.container_port
  cpu                                   = var.runtime.cpu
  memory                                = var.runtime.memory
  desired_count                         = var.runtime.initial_desired_count
  environment                           = local.container_environment
  secrets                               = local.container_secrets
  execution_secret_arns                 = local.container_execution_arns
  execution_kms_key_arns                = var.runtime.execution_kms_key_arns
  app_policy_json                       = var.runtime.app_policy_json
  first_task_definition_arn             = var.runtime.first_task_definition_arn
  health_check                          = var.runtime.health_check
  log_retention_days                    = var.runtime.log_retention_days
  tags                                  = var.tags
}
resource "aws_vpc_security_group_ingress_rule" "gateway" {
  lifecycle {
    precondition {
      condition     = data.aws_service_discovery_service.finance.arn == var.finance_discovery_service_arn
      error_message = "Finance Cloud Map ARN must match the service name in the shared namespace."
    }
    # Owner must match the naming module: the infra apply role scopes security groups by this tag.
    precondition {
      condition     = try(var.tags["Owner"], "") == module.naming.owner_tag
      error_message = "tags.Owner must be \"${module.naming.owner_tag}\": the infra apply role scopes security groups and Cloud Map services by this tag."
    }
    # The bootstrap roles must be the ones this service uses: the apply role's IAM grants name these exact role names.
    precondition {
      condition     = endswith(var.finance_roles.execution_role_arn, "/${module.naming.service_name}-execution") && endswith(var.finance_roles.task_role_arn, "/${module.naming.service_name}-task")
      error_message = "finance_roles must name the roles ${module.naming.service_name}-execution and ${module.naming.service_name}-task (the names bootstrap creates and the apply role is scoped to)."
    }
    # Shared DB admin secret check lives in variables.tf (runtime validation): it must run on every plan, including
    # targeted plans of the ECS resources that never reach this gateway rule.
  }
  security_group_id            = module.service.security_group_id
  referenced_security_group_id = var.gateway_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.runtime.container_port
  to_port                      = var.runtime.container_port
  description                  = "Gateway to finance"
}
