locals {
  # carelog-be prod profile contract for DEV, applied only with carelog_core_auth.enabled. These win over
  # runtime.environment. Sources: application-prod.yml, EnrollmentController (@ConditionalOnProperty
  # carelog.identity.enrollment.enabled), InternalIdentityClaimsController.
  # Loopback flags (carelog-be f03f178, docs/operations/internal-loopback-boundary.md). Enrollment PUT is loopback-only
  # whenever the TLS listener exists (core auth requires it). Claims stay open on 8080 while the preserved core_claims
  # SG rule exists (old Core rev:3 calls claims over 8080). Clearing that rule flips claims to loopback-only.
  core_auth_environment = var.carelog_core_auth.enabled ? merge({
    SPRING_PROFILES_ACTIVE                        = "prod"
    CARELOG_ENVIRONMENT                           = "dev"
    CARELOG_FLYWAY_ENABLED                        = "false"
    SPRING_FLYWAY_ENABLED                         = "false"
    VALKEY_TLS_ENABLED                            = tostring(var.carelog_core_auth.valkey_tls_enabled)
    CARELOG_IDENTITY_ENROLLMENT_ENABLED           = "true"
    CARELOG_INTERNAL_IDENTITY_CLAIMS_ENABLED      = "true"
    CARELOG_INTERNAL_CLAIMS_LOOPBACK_ONLY_ENABLED = tostring(var.preserve.core_claims_security_group_id == null)
  }, local.tls_enabled ? { CARELOG_INTERNAL_LOOPBACK_ONLY_ENABLED = "true" } : {}) : {}
  # Aurora Serverless v2 wakes from 0 ACU in about 15s, so the first pool connection can fail. Hikari keeps retrying
  # pool initialization for up to 60s (default 1ms = fail on the first attempt). Applied only with carelog_core_auth
  # (the DEV opt-in), and only when runtime.environment does not already set the key: an operator value always wins.
  # Connection timeout is not set here: the prod profile default DB_CONNECTION_TIMEOUT_MS=30000 already meets 15s+.
  db_startup_env = var.carelog_core_auth.enabled ? {
    for k, v in { SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT = "60000" } : k => v
    if !contains(keys(var.runtime.environment), k)
  } : {}
  # /run/secrets is required by the prod configtree import (spring.config.import, non-optional).
  runtime_config_volume = "runtime-config"
  # Live config volume. preserve.config_volume_name keeps the live one (mounted at /run/secrets) with the opt-in off;
  # with the opt-in on and a preserved name, the preserved name replaces runtime-config instead of adding a second mount.
  config_volume = var.preserve.config_volume_name != null ? var.preserve.config_volume_name : (var.carelog_core_auth.enabled ? local.runtime_config_volume : null)

  # TLS enrollment sidecar (carelog_core_auth.https_enrollment). Terminates TLS on the task IP:8443 and forwards to the
  # app on 127.0.0.1:8080. The app keeps its 8080 mapping unchanged, so Gateway and Core claims paths are not affected.
  tls_enabled = var.carelog_core_auth.enabled && var.carelog_core_auth.https_enrollment != null
  tls_volume  = "carelog-tls"
  tls_port    = 8443
  # Single source for the Cloud Map / ECS service name, the cert SAN and the Core origin host.
  # service_name_override is for a later naming decision and is intentionally unset.
  service_name = coalesce(var.service_name_override, "dev-carelog")
  tls_dns_name = var.shared.namespace_name == null ? null : "${local.service_name}.${var.shared.namespace_name}"
  # Cloud Map name of the Carelog service (module name below). Core verifies this host against the certificate SAN.
  tls_container = local.tls_enabled ? [{
    name         = "carelog-tls-proxy"
    image        = var.carelog_core_auth.https_enrollment.proxy_image
    essential    = true
    portMappings = [{ containerPort = local.tls_port, protocol = "tcp" }]
    # Proxy checks the served certificate against this name (SAN). Same value as the Core origin host.
    # Proxy inputs per the image contract (candidates/carelog-tls-8443/proxy/proxy-entrypoint.sh). The root CA is public.
    # Two-tier is required: the served chain must be leaf + issuing CA and verify to the public root.
    environment = [
      { name = "TLS_EXPECTED_DNS_SAN", value = local.tls_dns_name },
      { name = "TLS_ROOT_CA_PEM", value = var.carelog_core_auth.https_enrollment.root_ca_pem },
      { name = "TWO_TIER_REQUIRED", value = "true" },
    ]
    mountPoints = [{ sourceVolume = local.tls_volume, containerPath = "/run/carelog-tls", readOnly = false }]
    secrets     = [{ name = "TLS_BUNDLE_JSON", valueFrom = var.carelog_core_auth.https_enrollment.server_bundle_secret_arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = "/ecs/${local.service_name}"
        awslogs-region        = var.region
        awslogs-stream-prefix = "tls-proxy"
      }
    }
    # ECS ignores the image HEALTHCHECK. Proves: nginx master alive, TASK_IP:8443 listening, the served certificate equals
    # the bundle certificate file, and the app is reachable on loopback 8080.
    healthCheck = {
      command     = ["CMD-SHELL", "kill -0 $(cat /run/nginx.pid) && IP=$(grep -o 'listen [0-9.]*:8443' /etc/nginx/conf.d/default.conf | head -n 1 | cut -d' ' -f2 | cut -d: -f1) && nc -z $IP 8443 && nc -z 127.0.0.1 8080 && S=$(openssl s_client -connect $IP:8443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 | cut -d= -f2) && F=$(openssl x509 -in /run/carelog-tls/server.crt -noout -fingerprint -sha256 | cut -d= -f2) && [ -n \"$S\" ] && [ \"$S\" = \"$F\" ]"]
      interval    = 30
      timeout     = 10
      retries     = 3
      startPeriod = 300
    }
  }] : []
}

module "service" {
  source                                = "../../../modules/ecs-service"
  secret_scope                          = var.secret_scope
  region                                = var.region
  name                                  = local.service_name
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
  environment                           = merge(var.runtime.environment, local.db_startup_env, local.core_auth_environment)
  secrets                               = var.runtime.secrets
  execution_secret_arns                 = local.tls_enabled ? setunion(var.runtime.execution_secret_arns, toset([var.carelog_core_auth.https_enrollment.server_bundle_secret_arn])) : var.runtime.execution_secret_arns
  execution_kms_key_arns                = local.tls_enabled ? setunion(var.runtime.execution_kms_key_arns, var.carelog_core_auth.https_enrollment.kms_key_arns) : var.runtime.execution_kms_key_arns
  app_policy_json                       = var.runtime.app_policy_json
  first_task_definition_arn             = var.runtime.first_task_definition_arn
  health_check                          = var.runtime.health_check
  log_retention_days                    = var.runtime.log_retention_days
  volume_names                          = setunion(local.config_volume == null ? toset([]) : toset([local.config_volume]), local.tls_enabled ? toset([local.tls_volume]) : toset([]))
  additional_containers                 = local.tls_container
  additional_ecr_repository_arns        = local.tls_enabled ? toset([var.carelog_core_auth.https_enrollment.ecr_repository_arn]) : toset([])
  app_mount_points = local.config_volume == null ? [] : [{
    source_volume  = local.config_volume
    container_path = "/run/secrets"
    read_only      = true
  }]
  tags = var.tags
}

# Gateway reaches carelog on the product port (unchanged).
resource "aws_vpc_security_group_ingress_rule" "gateway" {
  security_group_id            = module.service.security_group_id
  referenced_security_group_id = var.gateway_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.runtime.container_port
  to_port                      = var.runtime.container_port
  description                  = "Gateway to carelog"
}

# Core reaches the TLS listener only (8443: enrollment PUT and claims GET). No Core rule on the product port.
resource "aws_vpc_security_group_ingress_rule" "core_enrollment_tls" {
  count                        = local.tls_enabled ? 1 : 0
  security_group_id            = module.service.security_group_id
  referenced_security_group_id = var.carelog_core_auth.core_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = local.tls_port
  to_port                      = local.tls_port
  description                  = "Core to carelog private enrollment TLS"
}

# Live DEV rule: Core to the product port for identity claims. Not created by default (the TLS path above replaces it).
# Kept while the live service still depends on it; count moves the address to [0], so the moved block keeps the state object.
resource "aws_vpc_security_group_ingress_rule" "core_claims" {
  count                        = var.preserve.core_claims_security_group_id == null ? 0 : 1
  security_group_id            = module.service.security_group_id
  referenced_security_group_id = var.preserve.core_claims_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.runtime.container_port
  to_port                      = var.runtime.container_port
  description                  = "Core to Carelog identity claims"
}

moved {
  from = aws_vpc_security_group_ingress_rule.core_claims
  to   = aws_vpc_security_group_ingress_rule.core_claims[0]
}

# Fails the plan when verify-full is requested but the datasource is not fully verified (no-op when disabled).
# The JDBC URL must carry sslmode=verify-full and the exact CA path as whole query parameters. The Hikari property
# (datasource properties) must not disagree: absent or verify-full. Otherwise the effective mode is ambiguous.
resource "terraform_data" "database_tls_contract" {
  count = var.database_tls.enabled ? 1 : 0
  lifecycle {
    precondition {
      condition = (
        can(regex("[?&]sslmode=verify-full(&|$)", lookup(var.runtime.environment, "SPRING_DATASOURCE_URL", ""))) &&
        can(regex("[?&]sslrootcert=${replace(var.database_tls.root_cert_path, ".", "\\.")}(&|$)", lookup(var.runtime.environment, "SPRING_DATASOURCE_URL", ""))) &&
        lookup(var.runtime.environment, "SPRING_DATASOURCE_HIKARI_DATA_SOURCE_PROPERTIES_SSLMODE", "verify-full") == "verify-full"
      )
      error_message = "With database_tls enabled, SPRING_DATASOURCE_URL must include sslmode=verify-full and sslrootcert=${var.database_tls.root_cert_path} as query parameters, and SPRING_DATASOURCE_HIKARI_DATA_SOURCE_PROPERTIES_SSLMODE must be absent or verify-full."
    }
  }
}
