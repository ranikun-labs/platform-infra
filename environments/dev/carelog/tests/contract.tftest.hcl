mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  region         = "ap-northeast-2"
  aws_account_id = "111122223333"
  shared = {
    vpc_id             = "vpc-0123456789abcdef0"
    private_subnet_ids = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
    cluster_arn        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
    namespace_id       = "ns-0123456789abcdef0"
  }
  gateway_security_group_id = "sg-0123456789abcdef0"
  runtime = {
    container_port     = 8080
    image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
    cpu                = 256
    memory             = 512
    environment = {
      SPRING_DATASOURCE_URL        = "jdbc:postgresql://carelog-db.example.internal:5432/carelog"
      REDIS_HOST                   = "carelog-valkey.example.internal"
      REDIS_PORT                   = "6379"
      CARELOG_CORS_ALLOWED_ORIGINS = "https://dev-carelog.example.internal"
      JWT_ACCESS_TOKEN_VALIDITY    = "900000"
      JWT_REFRESH_TOKEN_VALIDITY   = "1209600000"
    }
    secrets = {
      SPRING_DATASOURCE_USERNAME                      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user"
      SPRING_DATASOURCE_PASSWORD                      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"
      JWT_SECRET_KEY                                  = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/jwt"
      GATEWAY_INTERNAL_SECRET                         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/gateway"
      CARELOG_IDENTITY_ENROLLMENT_SERVICE_SECRET      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/enrollment"
      CARELOG_INTERNAL_IDENTITY_CLAIMS_SERVICE_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/claims"
    }
    execution_secret_arns = [
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/jwt",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/gateway",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/enrollment",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/claims",
    ]
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

run "gateway_only_service_ingress" {
  command = plan

  assert {
    condition     = aws_vpc_security_group_ingress_rule.gateway.referenced_security_group_id == var.gateway_security_group_id && aws_vpc_security_group_ingress_rule.gateway.from_port == var.runtime.container_port && var.runtime.initial_desired_count == 0
    error_message = "Only SCG should be able to reach the private product port, with a zero-task bootstrap."
  }
}

# Opt-in off: the container must keep the pre-change shape exactly (only the operator's env and secrets, no mounts).
run "default_container_matches_baseline" {
  command = plan

  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].environment == [for k in sort(keys(var.runtime.environment)) : { name = k, value = var.runtime.environment[k] }]
    error_message = "With carelog_core_auth disabled the container environment must equal runtime.environment."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].secrets == [for k in sort(keys(var.runtime.secrets)) : { name = k, valueFrom = var.runtime.secrets[k] }]
    error_message = "With carelog_core_auth disabled the container secrets must equal runtime.secrets."
  }
  assert {
    condition     = !contains(keys(jsondecode(module.service.baseline_container_definitions)[0]), "mountPoints")
    error_message = "With carelog_core_auth disabled there must be no /run/secrets mount and no Core ingress."
  }
}

run "core_auth_enabled_applies_prod_contract" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = { proxy_image = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy", server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
      root_ca_pem = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----" }
    }
  }

  assert {
    condition = alltrue([
      contains(jsondecode(module.service.baseline_container_definitions)[0].environment, { name = "SPRING_PROFILES_ACTIVE", value = "prod" }),
      contains(jsondecode(module.service.baseline_container_definitions)[0].environment, { name = "VALKEY_TLS_ENABLED", value = "true" }),
      contains(jsondecode(module.service.baseline_container_definitions)[0].environment, { name = "CARELOG_IDENTITY_ENROLLMENT_ENABLED", value = "true" }),
      contains(jsondecode(module.service.baseline_container_definitions)[0].environment, { name = "CARELOG_INTERNAL_IDENTITY_CLAIMS_ENABLED", value = "true" }),
    ])
    error_message = "Enabled Core auth must set the carelog-be prod profile contract."
  }
  assert {
    condition     = contains(jsondecode(module.service.baseline_container_definitions)[0].environment, { name = "SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT", value = "60000" })
    error_message = "Enabled Core auth must retry the first Aurora pool connection for 60s (Hikari initialization-fail-timeout)."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].mountPoints == [{ sourceVolume = "runtime-config", containerPath = "/run/secrets", readOnly = true }]
    error_message = "Enabled Core auth must mount runtime-config read-only at /run/secrets."
  }
}

run "core_auth_requires_valkey_tls_and_core_sg" {
  command = plan

  variables {
    carelog_core_auth = { enabled = true }
  }
  expect_failures = [var.carelog_core_auth]
}

run "rejects_non_arn_core_sg" {
  command = plan

  variables {
    carelog_core_auth = { enabled = false, core_security_group_id = "not-a-sg" }
  }
  expect_failures = [var.carelog_core_auth]
}

run "core_auth_rejects_plaintext_secret_values" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    carelog_core_auth = { enabled = true, valkey_tls_enabled = true, core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = { proxy_image = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy", server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
    root_ca_pem = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----" } }
    runtime = merge(var.runtime, {
      secrets = merge(var.runtime.secrets, { JWT_SECRET_KEY = "not-an-arn-plaintext-value" })
    })
  }

  expect_failures = [var.runtime]
}

run "core_auth_rejects_shared_enrollment_and_claims_secret" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    carelog_core_auth = { enabled = true, valkey_tls_enabled = true, core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = { proxy_image = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy", server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
    root_ca_pem = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----" } }
    runtime = merge(var.runtime, {
      secrets = merge(var.runtime.secrets, {
        CARELOG_INTERNAL_IDENTITY_CLAIMS_SERVICE_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/enrollment"
      })
    })
  }

  expect_failures = [var.runtime]
}

run "https_origin_null_without_listener" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
  }

  assert {
    condition     = output.carelog_private_https_origin == null
    error_message = "Without https_enrollment there is no Core origin; no plaintext origin is exported."
  }
}

# Private HTTPS enrollment listener (TLS sidecar on 8443). Gated by carelog_core_auth; the app's 8080 mapping stays.
run "https_enrollment_sidecar_plans_listener" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }

  assert {
    condition     = output.carelog_private_https_origin == "https://dev-carelog.dev.internal:8443"
    error_message = "Core enrollment and claims share one HTTPS origin on port 8443 with the Cloud Map host."
  }
  assert {
    condition     = length([for c in jsondecode(module.service.baseline_container_definitions) : c if c.name == "carelog-tls-proxy"]) == 1
    error_message = "The TLS sidecar container must be in the task definition."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].portMappings == [{ containerPort = 8080, protocol = "tcp" }]
    error_message = "The app container keeps its 8080 mapping; the sidecar must not change the product port."
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.core_enrollment_tls) == 1 && aws_vpc_security_group_ingress_rule.core_enrollment_tls[0].from_port == 8443 && aws_vpc_security_group_ingress_rule.core_enrollment_tls[0].referenced_security_group_id == "sg-0123456789abcdef1"
    error_message = "Only the Core security group may reach 8443."
  }
  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[1].environment : e.value if e.name == "TLS_EXPECTED_DNS_SAN"] == ["dev-carelog.dev.internal"]
    error_message = "The proxy must check the certificate SAN against the same host Core uses."
  }
}

run "https_enrollment_requires_core_auth" {
  command = plan

  variables {
    carelog_core_auth = {
      enabled = false
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }
  expect_failures = [var.carelog_core_auth]
}

run "https_enrollment_rejects_unpinned_image" {
  command = plan

  variables {
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy:latest"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }
  expect_failures = [var.carelog_core_auth]
}

# One input renames the service and moves the SAN, the origin host and the log group together.
run "service_name_override_moves_one_source" {
  command = plan

  variables {
    shared                = merge(var.shared, { namespace_name = "dev.internal" })
    service_name_override = "ranikun-carelog-dev-api"
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }

  assert {
    condition     = output.carelog_private_https_origin == "https://ranikun-carelog-dev-api.dev.internal:8443"
    error_message = "The origin host must follow the single service-name source."
  }
  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[1].environment : e.value if e.name == "TLS_EXPECTED_DNS_SAN"] == ["ranikun-carelog-dev-api.dev.internal"]
    error_message = "The proxy SAN must follow the same service-name source as the origin."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[1].logConfiguration.options["awslogs-group"] == "/ecs/ranikun-carelog-dev-api"
    error_message = "The sidecar log group must follow the service name."
  }
}

run "https_enrollment_requires_namespace" {
  command = plan

  variables {
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }
  expect_failures = [var.carelog_core_auth]
}

# Live preservation (no opt-in). Defaults add nothing; the live values keep the deployed service's name, config volume,
# health-check start period, Core claims rule and identity settings in one plan.
run "preserve_defaults_add_no_core_claims_rule" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.core_claims) == 0 && var.preserve.assign_public_ip == false && var.preserve.service_discovery_custom_health_check == true
    error_message = "Unset preservation inputs must match the previous behavior: no Core claims rule and the Cloud Map health check kept."
  }
}

run "live_preserve_keeps_deployed_shape_with_opt_in_off" {
  command = plan

  variables {
    service_name_override = "ranikun-carelog-dev-api"
    preserve = {
      assign_public_ip                      = true
      execution_permissions_boundary_arn    = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
      task_permissions_boundary_arn         = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions         = true
      service_discovery_custom_health_check = true
      config_volume_name                    = "config-tree"
      core_claims_security_group_id         = "sg-0123456789abcdef1"
    }
    runtime = merge(var.runtime, {
      health_check = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 300 }
    })
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.core_claims) == 1 && aws_vpc_security_group_ingress_rule.core_claims[0].referenced_security_group_id == "sg-0123456789abcdef1" && aws_vpc_security_group_ingress_rule.core_claims[0].from_port == 8080
    error_message = "The live Core claims rule must keep its address (core_claims[0]) and its port."
  }
  assert {
    condition     = output.service_name == "ranikun-carelog-dev-api" && jsondecode(module.service.baseline_container_definitions)[0].name == "ranikun-carelog-dev-api"
    error_message = "The live service name must also name the container the release workflow targets."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].mountPoints == [{ sourceVolume = "config-tree", containerPath = "/run/secrets", readOnly = true }]
    error_message = "The live config-tree volume must be mounted read-only at /run/secrets even with the opt-in off."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].healthCheck.startPeriod == 300
    error_message = "The live health-check start period is 300 seconds."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].environment == [for k in sort(keys(var.runtime.environment)) : { name = k, value = var.runtime.environment[k] }]
    error_message = "With the opt-in off the container environment must stay the operator's environment."
  }
}

run "preserved_config_volume_replaces_opt_in_volume" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    preserve = {
      config_volume_name = "config-tree"
    }
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }

  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[0].mountPoints == [{ sourceVolume = "config-tree", containerPath = "/run/secrets", readOnly = true }]
    error_message = "A preserved config volume must replace runtime-config, not add a second mount at /run/secrets."
  }
}

run "preserve_rejects_non_policy_boundary" {
  command = plan

  variables {
    preserve = { execution_permissions_boundary_arn = "dev-boundary-execution" }
  }
  expect_failures = [var.preserve]
}

# Loopback flags follow the preserved claims rule. Enrollment is loopback-only whenever the TLS listener exists.
run "loopback_claims_open_while_core_claims_rule_exists" {
  command = plan

  variables {
    shared                = merge(var.shared, { namespace_name = "dev.internal" })
    service_name_override = "ranikun-carelog-dev-api"
    preserve = {
      core_claims_security_group_id = "sg-0123456789abcdef1"
    }
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }

  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[0].environment : e.value if e.name == "CARELOG_INTERNAL_LOOPBACK_ONLY_ENABLED"] == ["true"]
    error_message = "Enrollment PUT must be loopback-only when the TLS listener exists."
  }
  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[0].environment : e.value if e.name == "CARELOG_INTERNAL_CLAIMS_LOOPBACK_ONLY_ENABLED"] == ["false"]
    error_message = "Claims must stay open on 8080 while the preserved core_claims rule exists (old Core rev:3 window)."
  }
  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[1].environment : e.value if e.name == "TLS_ROOT_CA_PEM"] == ["-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"] && [for e in jsondecode(module.service.baseline_container_definitions)[1].environment : e.value if e.name == "TWO_TIER_REQUIRED"] == ["true"]
    error_message = "The proxy must receive the public root and TWO_TIER_REQUIRED=true."
  }
  assert {
    condition     = jsondecode(module.service.baseline_container_definitions)[1].name == "carelog-tls-proxy" && output.carelog_private_https_origin == "https://ranikun-carelog-dev-api.dev.internal:8443"
    error_message = "Proxy container name and the Core origin must follow the single service-name source."
  }
}

run "loopback_claims_only_after_core_claims_rule_cleared" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    preserve = {
      core_claims_security_group_id = null
    }
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN CERTIFICATE-----\nMIIBtestrootpublic\n-----END CERTIFICATE-----"
      }
    }
  }

  assert {
    condition     = [for e in jsondecode(module.service.baseline_container_definitions)[0].environment : e.value if e.name == "CARELOG_INTERNAL_CLAIMS_LOOPBACK_ONLY_ENABLED"] == ["true"]
    error_message = "With the core_claims rule cleared, claims must become loopback-only."
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.core_claims) == 0
    error_message = "Clearing the transition input must remove the 8080 Core claims rule."
  }
}

run "root_ca_rejects_private_key_material" {
  command = plan

  variables {
    shared = merge(var.shared, { namespace_name = "dev.internal" })
    carelog_core_auth = {
      enabled                = true
      valkey_tls_enabled     = true
      core_security_group_id = "sg-0123456789abcdef1"
      https_enrollment = {
        proxy_image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog-tls-proxy@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ecr_repository_arn       = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog-tls-proxy"
        server_bundle_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle"
        root_ca_pem              = "-----BEGIN PRIVATE KEY-----\nMIIBkey\n-----END PRIVATE KEY-----"
      }
    }
  }
  expect_failures = [var.carelog_core_auth]
}

# Verify-full is opt-in. Off keeps the URL contract; on requires verify-full plus the RDS CA path in the URL itself.
run "database_tls_off_has_no_contract_resource" {
  command = plan

  assert {
    condition     = length(terraform_data.database_tls_contract) == 0
    error_message = "With database_tls off, no verify-full contract resource may exist."
  }
}

run "database_tls_on_accepts_verify_full_url" {
  command = plan

  variables {
    database_tls = { enabled = true }
    runtime = {
      container_port     = 8080
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
      cpu                = 256
      memory             = 512
      environment = {
        SPRING_DATASOURCE_URL        = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/run/rds-ca.pem"
        REDIS_HOST                   = "carelog-valkey.example.internal"
        REDIS_PORT                   = "6379"
        CARELOG_CORS_ALLOWED_ORIGINS = "https://dev-carelog.example.internal"
        JWT_ACCESS_TOKEN_VALIDITY    = "900000"
        JWT_REFRESH_TOKEN_VALIDITY   = "1209600000"
      }
      secrets                = { SPRING_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  assert {
    condition     = length(terraform_data.database_tls_contract) == 1
    error_message = "verify-full must be checked when database_tls is on."
  }
}

# require mode with the CA path must still fail: the contract is verify-full, not the CA alone.
run "database_tls_rejects_require_with_rootcert" {
  command = plan

  variables {
    database_tls = { enabled = true }
    runtime = {
      container_port     = 8080
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
      cpu                = 256
      memory             = 512
      environment = {
        SPRING_DATASOURCE_URL        = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=require&sslrootcert=/run/rds-ca.pem"
        REDIS_HOST                   = "carelog-valkey.example.internal"
        REDIS_PORT                   = "6379"
        CARELOG_CORS_ALLOWED_ORIGINS = "https://dev-carelog.example.internal"
        JWT_ACCESS_TOKEN_VALIDITY    = "900000"
        JWT_REFRESH_TOKEN_VALIDITY   = "1209600000"
      }
      secrets                = { SPRING_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  expect_failures = [terraform_data.database_tls_contract]
}

# A longer path that starts with the CA path must not satisfy the exact-parameter check.
run "database_tls_rejects_rootcert_suffix" {
  command = plan

  variables {
    database_tls = { enabled = true }
    runtime = {
      container_port     = 8080
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
      cpu                = 256
      memory             = 512
      environment = {
        SPRING_DATASOURCE_URL        = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/run/rds-ca.pem.bak"
        REDIS_HOST                   = "carelog-valkey.example.internal"
        REDIS_PORT                   = "6379"
        CARELOG_CORS_ALLOWED_ORIGINS = "https://dev-carelog.example.internal"
        JWT_ACCESS_TOKEN_VALIDITY    = "900000"
        JWT_REFRESH_TOKEN_VALIDITY   = "1209600000"
      }
      secrets                = { SPRING_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  expect_failures = [terraform_data.database_tls_contract]
}

# The URL is verify-full but the Hikari datasource property says require: the effective mode is ambiguous.
run "database_tls_rejects_hikari_require" {
  command = plan

  variables {
    database_tls = { enabled = true }
    runtime = {
      container_port     = 8080
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
      cpu                = 256
      memory             = 512
      environment = {
        SPRING_DATASOURCE_URL                                   = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/run/rds-ca.pem"
        SPRING_DATASOURCE_HIKARI_DATA_SOURCE_PROPERTIES_SSLMODE = "require"
        REDIS_HOST                                              = "carelog-valkey.example.internal"
        REDIS_PORT                                              = "6379"
        CARELOG_CORS_ALLOWED_ORIGINS                            = "https://dev-carelog.example.internal"
        JWT_ACCESS_TOKEN_VALIDITY                               = "900000"
        JWT_REFRESH_TOKEN_VALIDITY                              = "1209600000"
      }
      secrets                = { SPRING_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  expect_failures = [terraform_data.database_tls_contract]
}

# Hikari property agreeing with the URL keeps the contract satisfied.
run "database_tls_accepts_hikari_verify_full" {
  command = plan

  variables {
    database_tls = { enabled = true }
    runtime = {
      container_port     = 8080
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
      cpu                = 256
      memory             = 512
      environment = {
        SPRING_DATASOURCE_URL                                   = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/run/rds-ca.pem"
        SPRING_DATASOURCE_HIKARI_DATA_SOURCE_PROPERTIES_SSLMODE = "verify-full"
        REDIS_HOST                                              = "carelog-valkey.example.internal"
        REDIS_PORT                                              = "6379"
        CARELOG_CORS_ALLOWED_ORIGINS                            = "https://dev-carelog.example.internal"
        JWT_ACCESS_TOKEN_VALIDITY                               = "900000"
        JWT_REFRESH_TOKEN_VALIDITY                              = "1209600000"
      }
      secrets                = { SPRING_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-password"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  assert {
    condition     = length(terraform_data.database_tls_contract) == 1
    error_message = "verify-full must be checked when database_tls is on."
  }
}

run "database_tls_on_rejects_require_mode_url" {
  command = plan

  variables {
    database_tls = { enabled = true }
  }
  expect_failures = [terraform_data.database_tls_contract]
}
