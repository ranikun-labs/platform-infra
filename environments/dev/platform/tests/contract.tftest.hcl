mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

run "https_ingress_and_audit_disabled" {
  command = plan

  assert {
    condition     = aws_lb_listener.https[0].protocol == "HTTPS" && aws_lb_target_group.gateway[0].target_type == "ip" && aws_lb_target_group.gateway[0].health_check[0].port == "9091"
    error_message = "HTTPS must target SCG through its IP target group and separate readiness port."
  }
  assert {
    condition     = length(aws_sqs_queue.audit) == 0 && length(aws_sqs_queue.audit_dlq) == 0
    error_message = "Audit messaging must be opt-in."
  }
}

run "audit_enabled_with_explicit_contract" {
  command = plan

  variables {
    audit_contract = {
      reference           = "test-only-fixture"
      producer_role_names = ["test-dev-core-task"]
      consumer_role_name  = "test-dev-audit-task"
      visibility_timeout  = 60
      max_receive_count   = 5
      alarm_actions       = ["arn:aws:sns:ap-northeast-2:111122223333:test-dev-alarms"]
    }
  }

  assert {
    condition     = length(aws_sqs_queue.audit_dlq) == 1 && aws_sqs_queue.audit[0].sqs_managed_sse_enabled && aws_sqs_queue.audit_dlq[0].sqs_managed_sse_enabled
    error_message = "Audit delivery must use encryption and a dedicated DLQ."
  }
}

run "tunnel_no_alb_public_egress" {
  command = plan
  variables {
    enable_alb             = false
    workload_public_ip     = true
    certificate_arn        = null
    alb_ingress_cidrs      = []
    gateway_readiness_path = null
    gateway_cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef"
    }
  }
  assert {
    condition     = length(aws_lb.gateway) == 0 && length(aws_vpc_security_group_ingress_rule.gateway_alb) == 0 && module.gateway.service_name != null
    error_message = "No ALB may exist in the public egress tunnel mode."
  }
}

run "no_alb_requires_connector" {
  command = plan
  variables {
    enable_alb = false
  }
  expect_failures = [var.gateway_cloudflared]
}

# Opt-ins off: the composed Gateway and Core container inputs must be exactly the origin/main shape.
run "default_containers_match_origin" {
  command = plan

  assert {
    condition = alltrue([
      jsonencode(output.gateway_container_environment) == jsonencode({
        PLATFORM_GATEWAY_PORT            = "8080"
        PLATFORM_GATEWAY_MANAGEMENT_PORT = "9091"
        PLATFORM_GATEWAY_AUTH_URI        = "http://test-dev-core.dev.internal:8081"
      }),
      jsonencode(output.gateway_container_secrets) == jsonencode({}),
      jsonencode(output.core_container_environment) == jsonencode({ PLATFORM_CORE_PORT = "8081", SPRING_FLYWAY_ENABLED = "false" }),
      jsonencode(output.core_container_secrets) == jsonencode({}),
    ])
    error_message = "With dev_dual_auth disabled the Gateway and Core container inputs must match origin/main."
  }
}

# Migrations are separated from app start: the Core task must disable Spring Flyway by an explicit non-secret value.
run "core_flyway_disabled_explicitly" {
  command = plan

  assert {
    condition     = output.core_container_environment["SPRING_FLYWAY_ENABLED"] == "false"
    error_message = "Core container must set SPRING_FLYWAY_ENABLED=false explicitly (migrations run separately)."
  }
}

run "dev_dual_auth_enabled_plans_with_secret_arns" {
  command = plan
  variables {
    carelog_enrollment_origin            = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin                = "https://dev-carelog.dev.internal:8443"
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev"]
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_FINANCE_BE_URI"] == "http://ranikun-finance-dev-api.dev.internal:8080"
    error_message = "Gateway Finance route must use the Finance service name and port."
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_CARELOGREGISTRATIONALLOWEDORIGINS"] == "https://carelog-fe-dev.ranikunlabs.workers.dev"
    error_message = "Gateway task definition env must carry the DEV Carelog frontend origin for registration CORS."
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_UPSTREAM_UNAVAILABLE_MARKER_ENABLED"] == "true"
    error_message = "DEV Gateway must enable the product-down marker (RPL-201) for the DEV Worker wake signal."
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_CARELOG_REGISTRATION_ENABLED"] == "true"
    error_message = "Registration CORS only takes effect when the Gateway registration flag is on."
  }
  assert {
    condition     = module.core.service_name != null && module.gateway.service_name != null
    error_message = "DEV dual-auth must plan both services with the same Core and Gateway topology."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_BASE_URL"] == "https://dev-carelog.dev.internal:8443" && output.core_container_environment["PLATFORM_IDENTITY_PRODUCT_CLAIMS_BASE_URL"] == "https://dev-carelog.dev.internal:8443"
    error_message = "Core must call Carelog at the origin only; enrollment uses the HTTPS listener and claims use the same HTTPS listener origin."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_BASE_URL"] == "https://dev-carelog.dev.internal:8443" && startswith(output.core_container_environment["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_BASE_URL"], "https://")
    error_message = "Core rejects non-loopback http for enrollment, so the enrollment origin must be https."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_CONNECT_TIMEOUT"] == "5s" && output.core_container_environment["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_READ_TIMEOUT"] == "10s"
    error_message = "Carelog enrollment timeouts must be connect 5s and read 10s so a cold-wake first TLS connection is not failed by the 1s/2s defaults."
  }
  assert {
    condition     = output.core_container_environment["JAVA_TOOL_OPTIONS"] == "-Djavax.net.ssl.trustStore=/run/carelog-trust/cacerts -Djavax.net.ssl.trustStorePassword=changeit"
    error_message = "Core must read the derived truststore that trusts the Carelog enrollment CA."
  }
  assert {
    condition     = length([for c in jsondecode(module.core.baseline_container_definitions) : c if c.name == "core-trust-init" && c.essential == false]) == 1 && jsondecode(module.core.baseline_container_definitions)[0].dependsOn == [{ containerName = "core-trust-init", condition = "SUCCESS" }]
    error_message = "Core app must start only after the trust-init container succeeds."
  }
  assert {
    condition     = jsondecode(module.core.baseline_container_definitions)[0].mountPoints == [{ sourceVolume = "core-truststore", containerPath = "/run/carelog-trust", readOnly = true }]
    error_message = "Core app must mount the truststore read-only."
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_CARELOG_BE_URI"] == "http://dev-carelog.dev.internal:8080"
    error_message = "dual-auth must not override the Gateway Carelog backend; the gateway_runtime value stays authoritative."
  }
  assert {
    condition     = output.core_container_environment["SPRING_PROFILES_ACTIVE"] == "finance-reference,dev" && output.core_container_environment["PLATFORM_IDENTITY_REDIS_TLS_ENABLED"] == "false"
    error_message = "Core dual-auth profile and Redis TLS flag must come from the opt-in."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_DATASOURCE_INITIALIZATION_FAIL_TIMEOUT"] == "60000" && output.core_container_environment["SPRING_FLYWAY_CONNECT_RETRIES"] == "5"
    error_message = "DEV dual-auth Core must wait for Aurora resume: Hikari 60s and Flyway connect retries 5 (RPL-437)."
  }
}

# RPL-512: the carelog-rag route was removed from the Gateway, so its URI is no longer a required key.
# A gateway_runtime.environment without it must pass the dual-auth precondition and must not emit the key.
run "dev_dual_auth_passes_without_retired_rag_uri" {
  command = plan
  variables {
    carelog_enrollment_origin            = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin                = "https://dev-carelog.dev.internal:8443"
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev"]
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  assert {
    condition     = !contains(keys(output.gateway_container_environment), "PLATFORM_GATEWAY_CARELOG_RAG_URI") && output.gateway_container_environment["PLATFORM_GATEWAY_CARELOG_BE_URI"] == "http://dev-carelog.dev.internal:8080"
    error_message = "Without the retired RAG URI the Gateway must plan with no RAG key and keep the Carelog backend URI."
  }
}

run "dev_dual_auth_requires_secret_arns" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    dev_dual_auth = {
      enabled                    = true
      redis_tls_enabled          = true
      jwt_signing_key_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf:key::"
    }
  }
  expect_failures = [var.dev_dual_auth]
}

run "dev_dual_auth_requires_redis_tls_setting" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    dev_dual_auth = {
      enabled                            = true
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  expect_failures = [var.dev_dual_auth]
}

run "dev_dual_auth_requires_gateway_runtime_keys" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  # Empty gateway_runtime from the file-level fixture.
  expect_failures = [var.gateway_runtime]
}

run "carelog_origin_rejects_path" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://carelog.dev.internal/api"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "carelog_origin_rejects_userinfo_and_query" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://user@carelog.dev.internal?x=1"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "carelog_origin_rejects_non_http_scheme" {
  command = plan
  variables {
    carelog_enrollment_origin = "ftp://carelog.dev.internal"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "dev_dual_auth_requires_core_truststore" {
  command = plan
  variables {
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  expect_failures = [var.core_truststore]
}

run "dev_dual_auth_requires_claims_origin" {
  command = plan
  variables {
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  expect_failures = [var.carelog_claims_origin]
}

run "carelog_enrollment_rejects_plain_http" {
  command = plan
  variables {
    carelog_enrollment_origin = "http://dev-carelog.dev.internal:8080"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "core_truststore_rejects_unpinned_image" {
  command = plan
  variables {
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init:latest"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
  }
  expect_failures = [var.core_truststore]
}

run "carelog_claims_rejects_plain_http" {
  command = plan
  variables {
    carelog_claims_origin = "http://dev-carelog.dev.internal:8080"
  }
  expect_failures = [var.carelog_claims_origin]
}

# Live preservation without opt-ins: unset inputs keep the ALB and the previous task shape.
run "preserve_defaults_keep_alb_and_previous_shape" {
  command = plan

  assert {
    condition     = length(aws_lb.gateway) == 1 && var.gateway_preserve.assign_public_ip == false && var.core_preserve.assign_public_ip == false
    error_message = "Unset preservation inputs must keep the ALB and private, non-public tasks."
  }
  assert {
    condition     = var.gateway_preserve.service_discovery_custom_health_check == true && var.core_preserve.service_discovery_custom_health_check == true
    error_message = "The Cloud Map custom health check stays declared by default, as on main."
  }
}

# Live shape: no ALB, Tunnel sidecar, tasks in private subnets with a public IP, boundaries and trust conditions kept.
run "live_preserve_no_alb_tunnel_keeps_live_service_settings" {
  command = plan

  variables {
    enable_alb             = false
    certificate_arn        = null
    alb_ingress_cidrs      = []
    gateway_readiness_path = null
    gateway_cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef"
    }
    gateway_preserve = {
      assign_public_ip                      = true
      execution_permissions_boundary_arn    = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
      task_permissions_boundary_arn         = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions         = true
      service_discovery_custom_health_check = true
    }
    core_preserve = {
      assign_public_ip                      = true
      execution_permissions_boundary_arn    = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
      task_permissions_boundary_arn         = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions         = true
      service_discovery_custom_health_check = true
    }
  }

  assert {
    condition     = length(aws_lb.gateway) == 0 && output.gateway_target_group_arn == null && length(aws_vpc_security_group_ingress_rule.gateway_alb) == 0
    error_message = "Live DEV has no ALB: no load balancer, target group or ALB rule may be planned."
  }
  assert {
    condition     = module.gateway.service_name != null && module.core.service_name != null
    error_message = "Gateway and Core services must still plan with the live preserve inputs."
  }
}

run "preserve_rejects_non_policy_boundary" {
  command = plan

  variables {
    core_preserve = { task_permissions_boundary_arn = "dev-boundary-task" }
  }
  expect_failures = [var.core_preserve]
}

# Alternative Tunnel path: the live 2-container Gateway shape (app + cloudflared) from raw definitions, no ALB.
run "gateway_sidecar_alternative_path_keeps_two_containers" {
  command = plan

  variables {
    enable_alb             = false
    certificate_arn        = null
    alb_ingress_cidrs      = []
    gateway_readiness_path = null
    gateway_cloudflared    = null
    gateway_additional_containers = [{
      name      = "cloudflared"
      image     = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      essential = true
      command   = ["tunnel", "--no-autoupdate", "run"]
      secrets   = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }

  assert {
    condition     = length(jsondecode(module.gateway.baseline_container_definitions)) == 2 && [for c in jsondecode(module.gateway.baseline_container_definitions) : c.name][1] == "cloudflared"
    error_message = "The alternative Tunnel path must give the Gateway task its app container plus one cloudflared sidecar."
  }
  assert {
    condition     = length(aws_lb.gateway) == 0
    error_message = "The alternative Tunnel path is for ALB-free DEV only."
  }
}

run "sidecar_paths_are_exclusive" {
  command = plan

  variables {
    enable_alb = false
    gateway_additional_containers = [{
      name    = "cloudflared"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "--no-autoupdate", "run"]
      secrets = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef"
    }
  }
  expect_failures = [var.gateway_cloudflared]
}

# Gateway rollback safety: no task definition the IaC can register may carry a Quick Tunnel. Live :2 and :3 do.
run "gateway_baseline_has_no_quick_tunnel" {
  command = plan

  variables {
    enable_alb             = false
    workload_public_ip     = true
    certificate_arn        = null
    alb_ingress_cidrs      = []
    gateway_readiness_path = null
    gateway_cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef"
    }
  }

  assert {
    condition = alltrue([
      !strcontains(module.gateway.baseline_container_definitions, "cloudflared-quick"),
      !strcontains(module.gateway.baseline_container_definitions, "trycloudflare"),
      !strcontains(module.gateway.baseline_container_definitions, "--url"),
    ])
    error_message = "The Gateway baseline task definition must not contain a Quick Tunnel container or command."
  }
  assert {
    condition     = [for c in jsondecode(module.gateway.baseline_container_definitions) : c.name] == ["test-dev-gateway", "cloudflared"]
    error_message = "The Gateway baseline must be the app plus the named Tunnel connector only."
  }
}

# Quick Tunnel by container name (deny-list, even with the named-tunnel shape).
run "quick_tunnel_name_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name      = "cloudflared-quick"
      image     = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      essential = false
      command   = ["tunnel", "--no-autoupdate", "run"]
      secrets   = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# TUNNEL_URL env bypass with the named-tunnel command (deny-list only).
run "quick_tunnel_url_env_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name        = "cloudflared"
      image       = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command     = ["tunnel", "--no-autoupdate", "run"]
      secrets     = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
      environment = [{ name = "TUNNEL_URL", value = "http://localhost:8080" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# Single-dash -url spelling in a non-cloudflared container name (allow-list does not apply, deny-list catches it).
run "quick_tunnel_single_dash_url_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "tunnel-helper"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/helper@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "-url", "http://localhost:8080"]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# --hello-world demo tunnel hidden in a generic container (deny-list only).
run "quick_tunnel_hello_world_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "helper"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/helper@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["cloudflared", "--hello-world"]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# Named-tunnel command without the TUNNEL_TOKEN secret (allow-list only).
run "cloudflared_without_token_secret_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "cloudflared"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "--no-autoupdate", "run"]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# Cloudflared command that is not exactly tunnel --no-autoupdate run (allow-list only).
run "cloudflared_non_run_command_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "cloudflared"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "run"]
      secrets = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# Named Tunnel with a legitimate extra option (allow-list keeps the prefix and final run, not an exact match).
run "tunnel_extra_loglevel_option_is_allowed" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "cloudflared"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "--no-autoupdate", "--loglevel", "info", "run"]
      secrets = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }

  assert {
    condition     = length(jsondecode(module.gateway.baseline_container_definitions)) == 2
    error_message = "A structurally allowed container must be accepted and kept beside the app."
  }
}

# A non-app sidecar is checked by the allow-list, so a CORS value in a sidecar is rejected. The app's own CORS env is
# covered by the shared fixture (allow_gateway_app_cors_env) and the release jq test.
run "non_app_sidecar_with_cors_env_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name        = "helper"
      image       = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/helper@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      environment = [{ name = "SPRING_APPLICATION_JSON", value = "{\"spring\":{\"cloud\":{\"gateway\":{\"globalcors\":{\"add-to-simple-url-handler-mapping\":true}}}}}" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# Quick Tunnel flag in entryPoint with the = form (structural deny).
run "quick_tunnel_url_in_entrypoint_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name       = "helper"
      image      = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/helper@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      entryPoint = ["cloudflared", "--url=http://localhost:8080"]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

# A --url flag inside the otherwise allowed named-tunnel shape (deny-list catches it).
run "named_tunnel_with_url_flag_is_rejected" {
  command = plan

  variables {
    enable_alb          = false
    gateway_cloudflared = null
    gateway_additional_containers = [{
      name    = "cloudflared"
      image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      command = ["tunnel", "--no-autoupdate", "--url", "http://localhost:8080", "run"]
      secrets = [{ name = "TUNNEL_TOKEN", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef" }]
    }]
    gateway_additional_ecr_repository_arns = ["arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"]
  }
  expect_failures = [terraform_data.gateway_quick_tunnel_policy]
}

run "sidecar_images_must_be_digest_pinned" {
  command = plan

  variables {
    enable_alb = false
    gateway_additional_containers = [{
      name  = "cloudflared"
      image = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared:latest"
    }]
  }
  expect_failures = [var.gateway_additional_containers]
}

# One source for the Carelog host: the origin must be <service_name>.<namespace_name>:8443 (carelog output).
run "carelog_origin_must_match_namespace" {
  command = plan

  variables {
    carelog_enrollment_origin = "https://ranikun-carelog-dev-api.other.internal:8443"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "carelog_claims_origin_must_match_namespace" {
  command = plan

  variables {
    carelog_claims_origin = "https://ranikun-carelog-dev-api.other.internal:8443"
  }
  expect_failures = [var.carelog_claims_origin]
}

run "carelog_origin_requires_tls_port" {
  command = plan

  variables {
    carelog_enrollment_origin = "https://ranikun-carelog-dev-api.dev.internal"
  }
  expect_failures = [var.carelog_enrollment_origin]
}

run "carelog_origin_matches_carelog_output_shape" {
  command = plan

  variables {
    carelog_enrollment_origin = "https://ranikun-carelog-dev-api.dev.internal:8443"
    carelog_claims_origin     = "https://ranikun-carelog-dev-api.dev.internal:8443"
  }

  assert {
    condition     = var.carelog_enrollment_origin == var.carelog_claims_origin
    error_message = "Enrollment and claims use the same Carelog origin (one TLS listener)."
  }
}

run "carelog_registration_origin_rejects_path_wildcard_and_http" {
  command = plan
  variables {
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev/"]
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

run "carelog_registration_origin_rejects_wildcard" {
  command = plan
  variables {
    carelog_registration_allowed_origins = ["https://*.ranikunlabs.workers.dev"]
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

run "carelog_registration_origin_rejects_plain_http" {
  command = plan
  variables {
    carelog_registration_allowed_origins = ["http://carelog-fe-dev.ranikunlabs.workers.dev"]
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

run "carelog_registration_origin_requires_dev_dual_auth" {
  command = plan
  variables {
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev"]
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

# Port checks run with dual-auth enabled so that the port validation is the only one that can fail.
run "carelog_registration_origin_accepts_explicit_port_in_range" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev:8443", "https://carelog-fe-dev.ranikunlabs.workers.dev:65535"]
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }

  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_CARELOGREGISTRATIONALLOWEDORIGINS"] == "https://carelog-fe-dev.ranikunlabs.workers.dev:8443,https://carelog-fe-dev.ranikunlabs.workers.dev:65535"
    error_message = "Explicit ports 1-65535 (including 8443) must be accepted and passed through to the Gateway env."
  }
}

run "carelog_registration_origin_rejects_port_65536" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev:65536"]
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

run "carelog_registration_origin_rejects_port_zero" {
  command = plan
  variables {
    carelog_enrollment_origin = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin     = "https://dev-carelog.dev.internal:8443"
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
    }
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev:0"]
    gateway_runtime = merge(var.gateway_runtime, {
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "platform-valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "platform:gateway:"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/gateway-internal-AbCdEf"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      }
    })
    core_runtime = merge(var.core_runtime, {
      environment = {
        PLATFORM_IDENTITY_REDIS_HOST     = "platform-valkey.dev.internal"
        PLATFORM_IDENTITY_REDIS_PORT     = "6379"
        PLATFORM_IDENTITY_DATASOURCE_URL = "jdbc:postgresql://platform-db.dev.internal:5432/platform"
      }
      secrets = {
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
    })
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
  }
  expect_failures = [var.carelog_registration_allowed_origins]
}

run "idle_scale_to_zero_off_by_default" {
  command = plan

  assert {
    condition     = output.idle_scale_to_zero_alarm_name == null && length(output.idle_scale_to_zero_scalable_resource_ids) == 0
    error_message = "Idle scale-to-zero must be opt-in: no alarm and no scalable target by default."
  }
  assert {
    condition     = !contains(keys(output.gateway_container_environment), "JAVA_TOOL_OPTIONS")
    error_message = "Default Gateway task environment must not gain the access-log JVM option."
  }
}

run "idle_scale_to_zero_enabled_wiring" {
  command = plan

  variables {
    idle_scale_to_zero_enabled = true
  }

  assert {
    condition     = output.gateway_container_environment["JAVA_TOOL_OPTIONS"] == "-Dreactor.netty.http.server.accessLogEnabled=true"
    error_message = "Enabled idle scale-to-zero must turn on the Reactor Netty access log for the Gateway."
  }
  assert {
    condition     = !contains(keys(output.core_container_environment), "JAVA_TOOL_OPTIONS")
    error_message = "Core task environment must not be changed by the idle signal."
  }
  assert {
    condition     = output.idle_scale_to_zero_alarm_name == "test-dev-idle-scale-to-zero"
    error_message = "Alarm name must follow name_prefix."
  }
  assert {
    condition     = module.idle_scale_to_zero.alarm_evaluation_periods == 10
    error_message = "DEV idle scale-to-zero must wait 10 idle minutes before scaling to zero."
  }
  assert {
    condition = alltrue([for id in [
      "service/test-dev/test-dev-gateway", "service/test-dev/test-dev-core",
      "service/test-dev/ranikun-carelog-dev-api", "service/test-dev/ranikun-finance-dev-api",
    ] : contains(output.idle_scale_to_zero_scalable_resource_ids, id)])
    error_message = "Gateway, Core, Carelog and Finance must all be under the scale-to-zero policy."
  }
}

run "idle_scale_to_zero_hold_switch_defaults_on_and_passes_through" {
  command = plan

  variables {
    idle_scale_to_zero_enabled = true
  }

  assert {
    condition     = output.idle_scale_to_zero_alarm_actions_enabled == true
    error_message = "Alarm actions must stay enabled by default (hold switch default true)."
  }
}

run "idle_scale_to_zero_hold_switch_can_pause_actions" {
  command = plan

  variables {
    idle_scale_to_zero_enabled               = true
    idle_scale_to_zero_alarm_actions_enabled = false
  }

  assert {
    condition     = output.idle_scale_to_zero_alarm_actions_enabled == false && output.idle_scale_to_zero_alarm_name == "test-dev-idle-scale-to-zero"
    error_message = "Setting the hold switch false must pause the alarm actions and keep the alarm."
  }
}

run "idle_scale_to_zero_rejects_runtime_java_tool_options" {
  command = plan

  variables {
    idle_scale_to_zero_enabled = true
    gateway_runtime = {
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
      cpu                    = 256
      memory                 = 512
      environment            = { JAVA_TOOL_OPTIONS = "-Xmx256m" }
      secrets                = {}
      execution_secret_arns  = []
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  expect_failures = [var.gateway_runtime]
}

# U-10 (§17.3, §17.7 T3·T4·T6·T7): Core task role DynamoDB allow-list. Plan-only, no AWS calls.
# Deny cases are checked as "absent from every Allow statement" (IAM is allow-list; an unlisted action is denied).
run "core_dynamodb_policy_matches_section_17" {
  command = plan

  assert {
    condition     = alltrue([for a in flatten([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect == "Allow" ? s.Action : []]) : contains(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"], a)])
    error_message = "Core Allow actions must be exactly the §17.3 set (GetItem, PutItem, UpdateItem, Query on the index)."
  }

  assert {
    condition     = length([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s if s.Effect == "Allow" && anytrue([for r in s.Resource : strcontains(r, "oauth-state")])]) == 0
    error_message = "Core must have no Allow statement on oauth-state (§17.3, T3)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect != "Allow" || !anytrue([for r in s.Resource : strcontains(r, "identity-handoff")]) || s.Action == ["dynamodb:PutItem"]])
    error_message = "Core on identity-handoff must be PutItem only (T2, T4). Query, GetItem, UpdateItem, DeleteItem are denied."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect != "Allow" || !contains(s.Action, "dynamodb:Query") || alltrue([for r in s.Resource : endswith(r, "/index/pending-revoke-index")])])
    error_message = "Core Query is allowed only on pending-revoke-index (T5, T6, T7)."
  }

  assert {
    condition = alltrue([for a in [
      "dynamodb:DeleteItem", "dynamodb:Scan", "dynamodb:BatchGetItem", "dynamodb:BatchWriteItem",
      "dynamodb:ConditionCheckItem", "dynamodb:TransactWriteItems", "dynamodb:TransactGetItems",
      "dynamodb:ExecuteStatement", "dynamodb:BatchExecuteStatement", "dynamodb:ExecuteTransaction",
    ] : !contains(flatten([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect == "Allow" ? s.Action : []]), a)])
    error_message = "Core must not be allowed DeleteItem, Scan, batch, transaction, ConditionCheckItem or PartiQL actions."
  }

  # ttl Deny covers only account-status (§17.2.a: no ttl there). identity-handoff (§17.2.b) and
  # snapshot-session-revocation (§17.2.d) write ttl by contract, so they must not be under any ttl Deny.
  assert {
    condition     = length([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s if s.Effect == "Deny" && try(s.Condition["ForAnyValue:StringEquals"]["dynamodb:Attributes"], []) == ["ttl"]]) == 1
    error_message = "Exactly one ttl Deny statement must exist (dynamodb:Attributes = ttl)."
  }

  assert {
    condition     = length([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Resource if s.Effect == "Deny" && try(s.Condition["ForAnyValue:StringEquals"]["dynamodb:Attributes"], []) == ["ttl"]][0]) == 1 && endswith([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Resource if s.Effect == "Deny" && try(s.Condition["ForAnyValue:StringEquals"]["dynamodb:Attributes"], []) == ["ttl"]][0][0], ":table/dev-platform-account-status")
    error_message = "The ttl Deny must cover only the account-status table ARN (§17.2.a)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect != "Deny" || !anytrue([for r in s.Resource : strcontains(r, "identity-handoff") || strcontains(r, "snapshot-session-revocation")])])
    error_message = "No Deny may cover identity-handoff or snapshot-session-revocation: both write ttl by contract (§17.2.b, §17.2.d)."
  }
}

# U-10 follow-up (0e692e3 §17.2.a–d): table keys, GSIs, protection, PITR, TTL, and per-table Core action sets.
run "dynamodb_tables_match_section_17_2" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.account_status.hash_key == "accountId" && aws_dynamodb_table.account_status.range_key == null && length(aws_dynamodb_table.account_status.global_secondary_index) == 0
    error_message = "account-status: PK accountId, no sort key, no GSI (§17.2.a)."
  }

  assert {
    condition     = length(aws_dynamodb_table.account_status.ttl) == 0
    error_message = "account-status must have no TTL (§17.2.a)."
  }

  assert {
    condition     = aws_dynamodb_table.identity_handoff.hash_key == "nonceHash" && aws_dynamodb_table.identity_handoff.range_key == null && length(aws_dynamodb_table.identity_handoff.global_secondary_index) == 0
    error_message = "identity-handoff: PK nonceHash, no sort key, no GSI (§17.2.b)."
  }

  assert {
    condition     = aws_dynamodb_table.oauth_state.hash_key == "pk" && aws_dynamodb_table.oauth_state.range_key == null
    error_message = "oauth-state: PK pk (S), no sort key (§17.2.c)."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.projection_type if g.name == "grantId-index"][0] == "KEYS_ONLY" && [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.hash_key if g.name == "grantId-index"][0] == "grantId"
    error_message = "oauth-state grantId-index: hash grantId, KEYS_ONLY (§17.2.c)."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.projection_type if g.name == "uid-index"][0] == "ALL" && [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.hash_key if g.name == "uid-index"][0] == "uid"
    error_message = "oauth-state uid-index: hash uid, projection ALL (§17.2.c; findByUid returns index results directly)."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.projection_type if g.name == "userCode-index"][0] == "ALL" && [for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.hash_key if g.name == "userCode-index"][0] == "userCode"
    error_message = "oauth-state userCode-index: hash userCode, projection ALL (§17.2.c)."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.hash_key if g.name == "pending-revoke-index"][0] == "pendingRevoke" && [for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.range_key if g.name == "pending-revoke-index"][0] == "revokedAt" && [for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.projection_type if g.name == "pending-revoke-index"][0] == "KEYS_ONLY"
    error_message = "pending-revoke-index: hash pendingRevoke (S), range revokedAt (N), KEYS_ONLY (§17.2.d)."
  }

  assert {
    condition     = aws_dynamodb_table.snapshot_session_revocation.hash_key == "accountId" && aws_dynamodb_table.snapshot_session_revocation.range_key == "sid"
    error_message = "snapshot-session-revocation: PK accountId, SK sid (§17.2.d)."
  }

  assert {
    condition     = aws_dynamodb_table.account_status.deletion_protection_enabled && aws_dynamodb_table.snapshot_session_revocation.deletion_protection_enabled && aws_dynamodb_table.oauth_state.deletion_protection_enabled
    error_message = "Deletion protection must be on for account-status, snapshot-session-revocation and oauth-state (§17.2 공통)."
  }

  assert {
    condition     = aws_dynamodb_table.account_status.point_in_time_recovery[0].enabled && aws_dynamodb_table.oauth_state.point_in_time_recovery[0].enabled && aws_dynamodb_table.snapshot_session_revocation.point_in_time_recovery[0].enabled && aws_dynamodb_table.identity_handoff.point_in_time_recovery[0].enabled == false
    error_message = "PITR on for account-status, oauth-state, snapshot-session-revocation; off only on identity-handoff (§17.5)."
  }

  assert {
    condition     = aws_dynamodb_table.identity_handoff.ttl[0].attribute_name == "ttl" && aws_dynamodb_table.oauth_state.ttl[0].attribute_name == "ttl" && aws_dynamodb_table.snapshot_session_revocation.ttl[0].attribute_name == "ttl"
    error_message = "TTL attribute must be ttl on identity-handoff, oauth-state and snapshot-session-revocation."
  }

  assert {
    condition     = alltrue([for t in [aws_dynamodb_table.account_status, aws_dynamodb_table.identity_handoff, aws_dynamodb_table.oauth_state, aws_dynamodb_table.snapshot_session_revocation] : t.billing_mode == "PAY_PER_REQUEST"])
    error_message = "All four tables must be PAY_PER_REQUEST (§17.2 공통)."
  }

  assert {
    condition     = aws_dynamodb_table.account_status.name == "dev-platform-account-status" && aws_dynamodb_table.identity_handoff.name == "dev-platform-identity-handoff" && aws_dynamodb_table.oauth_state.name == "dev-platform-oauth-state" && aws_dynamodb_table.snapshot_session_revocation.name == "dev-platform-snapshot-session-revocation"
    error_message = "Table names must be dev-platform-<name> (§17.1)."
  }

  # Per-table Core action sets (§17.3). Each set is distinct; Query is checked separately (index only).
  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect == "Allow" && anytrue([for r in s.Resource : strcontains(r, "account-status")]) ? s.Action : []])))) == jsonencode(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"])
    error_message = "Core on account-status must be exactly GetItem, PutItem, UpdateItem (T1, T7)."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect == "Allow" && anytrue([for r in s.Resource : strcontains(r, "identity-handoff")]) ? s.Action : []])))) == jsonencode(["dynamodb:PutItem"])
    error_message = "Core on identity-handoff must be exactly PutItem (T2, T4)."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(output.core_dynamodb_identity_policy_json).Statement : s.Effect == "Allow" && anytrue([for r in s.Resource : strcontains(r, "snapshot-session-revocation")]) ? s.Action : []])))) == jsonencode(["dynamodb:GetItem", "dynamodb:Query", "dynamodb:UpdateItem"])
    error_message = "Core on snapshot-session-revocation must be GetItem, UpdateItem, and Query on the index (T5)."
  }
}

# U-10 M-14: on-demand caps on every table and GSI, and the boundary ARN contract.
run "dynamodb_on_demand_caps" {
  command = plan

  assert {
    condition     = alltrue([for t in [aws_dynamodb_table.account_status, aws_dynamodb_table.identity_handoff, aws_dynamodb_table.oauth_state, aws_dynamodb_table.snapshot_session_revocation] : t.on_demand_throughput[0].max_read_request_units == 100 && t.on_demand_throughput[0].max_write_request_units == 20])
    error_message = "Every table must cap on-demand throughput at 100 RRU and 20 WRU (M-14 DEV start values)."
  }

  assert {
    condition     = alltrue([for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.on_demand_throughput[0].max_read_request_units == 100 && g.on_demand_throughput[0].max_write_request_units == 20])
    error_message = "Every oauth-state GSI must carry the same on-demand caps (GSI writes count separately)."
  }

  assert {
    condition     = alltrue([for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.on_demand_throughput[0].max_read_request_units == 100 && g.on_demand_throughput[0].max_write_request_units == 20])
    error_message = "The pending-revoke-index GSI must carry the same on-demand caps."
  }
}

run "core_task_boundary_arn_must_be_platform_boundary" {
  command = plan
  variables {
    core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/other-boundary"
  }
  expect_failures = [var.core_task_permissions_boundary_arn]
}

# U-10 Lambda roles (§17.3). Per-role switches default false: the plan must create no role, policy or log group.
run "u10_lambda_roles_off_by_default_create_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.u10_lambda) == 0 && length(aws_iam_role_policy.u10_lambda) == 0 && length(aws_cloudwatch_log_group.u10_lambda) == 0
    error_message = "With every u10_lambda_roles_enabled entry false (default) no Lambda role, role policy or log group may be planned (DEV stays No changes)."
  }

  assert {
    condition     = length(output.u10_lambda_role_arns) == 0 && length(output.u10_lambda_policy_json) == 4
    error_message = "Switches off: no role ARNs, but the four policy documents must still be computed for review."
  }
}

# OAuth and MCP first: exactly 2 roles, 2 inline policies, 2 log groups. Snapshot roles and their log groups absent.
run "u10_lambda_oauth_and_mcp_only" {
  command = plan

  variables {
    u10_lambda_roles_enabled = {
      oauth           = true
      mcp_resource    = true
      snapshot_revoke = false
      snapshot_read   = false
    }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = length(aws_iam_role.u10_lambda) == 2 && length(aws_iam_role_policy.u10_lambda) == 2 && length(aws_cloudwatch_log_group.u10_lambda) == 2
    error_message = "oauth + mcp_resource enabled: exactly 2 roles, 2 role policies and 2 log groups."
  }

  assert {
    condition     = toset(keys(aws_iam_role.u10_lambda)) == toset(["oauth", "mcp_resource"]) && toset(keys(aws_cloudwatch_log_group.u10_lambda)) == toset(["oauth", "mcp_resource"])
    error_message = "Enabled keys must be exactly oauth and mcp_resource (no snapshot_revoke or snapshot_read resources)."
  }

  assert {
    condition     = toset(keys(aws_iam_role_policy.u10_lambda)) == toset(["oauth", "mcp_resource"])
    error_message = "Inline policies must exist only for the enabled roles."
  }

  assert {
    condition     = alltrue([for k, g in aws_cloudwatch_log_group.u10_lambda : g.name == "/aws/lambda/${local.u10_lambda_functions[k]}" && g.retention_in_days == 14])
    error_message = "Each enabled log group must be /aws/lambda/<function> with 14-day retention."
  }
}

# Partial object: omitted switches default to false (optional(bool, false)). Only oauth and mcp_resource are given.
run "u10_lambda_partial_switch_object_defaults_false" {
  command = plan

  variables {
    u10_lambda_roles_enabled = {
      oauth        = true
      mcp_resource = true
    }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = toset(keys(aws_iam_role.u10_lambda)) == toset(["oauth", "mcp_resource"]) && toset(keys(aws_iam_role_policy.u10_lambda)) == toset(["oauth", "mcp_resource"]) && toset(keys(aws_cloudwatch_log_group.u10_lambda)) == toset(["oauth", "mcp_resource"])
    error_message = "Omitted switches must default to false: only oauth and mcp_resource may get a role, policy and log group."
  }

  assert {
    condition     = var.u10_lambda_roles_enabled.snapshot_revoke == false && var.u10_lambda_roles_enabled.snapshot_read == false
    error_message = "Omitted snapshot_revoke and snapshot_read must resolve to false."
  }
}

# Flag on: trust is lambda.amazonaws.com only, every role carries the dev-platform-lambda boundary.
run "u10_lambda_roles_trust_and_boundary" {
  command = plan

  variables {
    u10_lambda_roles_enabled = {
      oauth           = true
      mcp_resource    = true
      snapshot_revoke = true
      snapshot_read   = true
    }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = length(aws_iam_role.u10_lambda) == 4 && length(aws_iam_role_policy.u10_lambda) == 4 && length(aws_cloudwatch_log_group.u10_lambda) == 4
    error_message = "All four switches on: four roles, four inline policies, four log groups."
  }

  assert {
    condition     = alltrue([for r in aws_iam_role.u10_lambda : r.permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"])
    error_message = "Every U-10 Lambda role must carry the dev-platform-lambda permissions boundary."
  }

  assert {
    condition     = alltrue([for r in aws_iam_role.u10_lambda : length(jsondecode(r.assume_role_policy).Statement) == 1 && jsondecode(r.assume_role_policy).Statement[0].Principal == { Service = ["lambda.amazonaws.com"] } && jsondecode(r.assume_role_policy).Statement[0].Action == ["sts:AssumeRole"]])
    error_message = "Trust must be exactly sts:AssumeRole for lambda.amazonaws.com (one statement, no other principal)."
  }

  assert {
    condition     = alltrue([for k, r in aws_iam_role.u10_lambda : r.name == "${local.u10_lambda_functions[k]}-exec"])
    error_message = "Role names must be <function>-exec, derived from the function names."
  }
}

# Enabled role without a boundary must fail the plan (no role without a boundary).
run "u10_lambda_boundary_required_when_enabled" {
  command = plan

  variables {
    u10_lambda_roles_enabled = {
      oauth           = true
      mcp_resource    = false
      snapshot_revoke = false
      snapshot_read   = false
    }
    lambda_permissions_boundary_arn = null
  }

  expect_failures = [aws_iam_role.u10_lambda]
}

run "u10_lambda_boundary_must_be_dev_platform_lambda" {
  command = plan

  variables {
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/other-boundary"
  }

  expect_failures = [var.lambda_permissions_boundary_arn]
}

# Allowed actions per role. Compares the distinct DynamoDB Allow actions with the exact §17.3 set.
run "u10_lambda_allowed_dynamodb_actions_match_section_17_3" {
  command = plan

  assert {
    condition     = jsonencode(sort(distinct([for a in flatten([for s in jsondecode(output.u10_lambda_policy_json["oauth"]).Statement : s.Effect == "Allow" ? s.Action : []]) : a if startswith(a, "dynamodb:")]))) == jsonencode(sort(["dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]))
    error_message = "OAuth Lambda Allow actions must be exactly the §17.3 set (GetItem, PutItem, UpdateItem, DeleteItem, ConditionCheckItem on oauth-state; Query on indexes; UpdateItem on handoff; GetItem on account-status)."
  }

  assert {
    condition     = jsonencode(sort(distinct([for a in flatten([for s in jsondecode(output.u10_lambda_policy_json["mcp_resource"]).Statement : s.Effect == "Allow" ? s.Action : []]) : a if startswith(a, "dynamodb:")]))) == jsonencode(["dynamodb:GetItem"])
    error_message = "MCP resource Lambda: GetItem only (§17.3)."
  }

  assert {
    condition     = jsonencode(sort(distinct([for a in flatten([for s in jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement : s.Effect == "Allow" ? s.Action : []]) : a if startswith(a, "dynamodb:")]))) == jsonencode(["dynamodb:UpdateItem"])
    error_message = "Revoke Lambda: UpdateItem only, one statement on the revocation table (§17.3, T16)."
  }

  assert {
    condition     = jsonencode(sort(distinct([for a in flatten([for s in jsondecode(output.u10_lambda_policy_json["snapshot_read"]).Statement : s.Effect == "Allow" ? s.Action : []]) : a if startswith(a, "dynamodb:")]))) == jsonencode(["dynamodb:GetItem"])
    error_message = "Snapshot read Lambda: GetItem only (§17.3, T18, T19)."
  }
}

# Denies: no Scan, batch, transaction or PartiQL in any role. DeleteItem only on the OAuth role.
run "u10_lambda_denies_scan_batch_transaction_partiql_and_delete" {
  command = plan

  assert {
    condition     = alltrue([for k, p in output.u10_lambda_policy_json : alltrue([for a in ["dynamodb:Scan", "dynamodb:BatchGetItem", "dynamodb:BatchWriteItem", "dynamodb:TransactWriteItems", "dynamodb:TransactGetItems", "dynamodb:ExecuteStatement", "dynamodb:BatchExecuteStatement", "dynamodb:ExecuteTransaction", "dynamodb:PartiQLSelect", "dynamodb:PartiQLInsert", "dynamodb:PartiQLUpdate", "dynamodb:PartiQLDelete"] : !contains(flatten([for s in jsondecode(p).Statement : s.Effect == "Allow" ? s.Action : []]), a)])])
    error_message = "No U-10 Lambda role may be allowed Scan, batch, transaction or PartiQL actions (§17.3)."
  }

  assert {
    condition     = alltrue([for k, p in output.u10_lambda_policy_json : k == "oauth" || !contains(flatten([for s in jsondecode(p).Statement : s.Effect == "Allow" ? s.Action : []]), "dynamodb:DeleteItem")])
    error_message = "DeleteItem is allowed only to the OAuth Lambda (token cleanup, §17.3). MCP, revoke and snapshot-read must not have it."
  }

  assert {
    condition     = length([for s in jsondecode(output.u10_lambda_policy_json["oauth"]).Statement : s if s.Effect == "Deny" && contains(s.Action, "dynamodb:DeleteItem") && try(s.Condition["ForAnyValue:StringLike"]["dynamodb:LeadingKeys"], []) == ["Grant#*"]]) == 1
    error_message = "OAuth role must carry an explicit Deny on DeleteItem for Grant# keys (grant rows are never deleted, §17.2.c)."
  }

  assert {
    condition     = alltrue([for k, p in output.u10_lambda_policy_json : alltrue([for s in jsondecode(p).Statement : s.Effect == "Allow" || contains(s.Action, "dynamodb:DeleteItem")])])
    error_message = "Only the Grant# DeleteItem Deny is a Deny statement. No other Deny may be listed for DeleteItem."
  }

  assert {
    condition     = alltrue([for k, p in output.u10_lambda_policy_json : alltrue([for s in jsondecode(p).Statement : s.Effect == "Allow" ? !contains(s.Action, "dynamodb:Query") || alltrue([for r in s.Resource : strcontains(r, "/index/")]) : true])])
    error_message = "Query is allowed only on index ARNs (§17.3). No Query on a base table."
  }
}

# Resource scoping: no wildcard DynamoDB resource, and each role touches only the tables §17.3 names.
run "u10_lambda_resources_scoped_no_wildcard_tables" {
  command = plan

  assert {
    condition     = alltrue([for k, p in output.u10_lambda_policy_json : alltrue([for s in jsondecode(p).Statement : alltrue([for r in s.Resource : !(strcontains(r, "dynamodb") && strcontains(r, "*"))])])])
    error_message = "No DynamoDB resource may contain a wildcard (no wildcard tables or indexes)."
  }

  assert {
    condition     = !strcontains(output.u10_lambda_policy_json["oauth"], "snapshot-session-revocation") && !strcontains(output.u10_lambda_policy_json["mcp_resource"], "snapshot-session-revocation") && !strcontains(output.u10_lambda_policy_json["snapshot_read"], "oauth-state") && !strcontains(output.u10_lambda_policy_json["snapshot_read"], "identity-handoff")
    error_message = "OAuth must not touch the revocation table (§17.3). Snapshot read must not touch oauth-state or identity-handoff."
  }

  assert {
    condition     = !strcontains(output.u10_lambda_policy_json["mcp_resource"], "identity-handoff") && !strcontains(output.u10_lambda_policy_json["snapshot_revoke"], "account-status") && !strcontains(output.u10_lambda_policy_json["snapshot_revoke"], "oauth-state") && !strcontains(output.u10_lambda_policy_json["snapshot_revoke"], "identity-handoff")
    error_message = "MCP must not touch identity-handoff. Revoke must touch only snapshot-session-revocation (§9.6.1, T17)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["oauth"]).Statement[2].Condition.StringEquals["dynamodb:ReturnValues"] == ["ALL_NEW"]
    error_message = "OAuth consume UpdateItem must use ReturnValues ALL_NEW (§17.2.b, accountId)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["mcp_resource"]).Statement[2].Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"] == ["AccessToken#*", "Grant#*"]
    error_message = "MCP oauth-state GetItem must be limited to AccessToken# and Grant# keys (§17.3)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["mcp_resource"]).Statement[2].Condition.Null["dynamodb:LeadingKeys"] == "false"
    error_message = "MCP oauth-state GetItem must require LeadingKeys to be present (Null = false), so the key filter cannot pass vacuously."
  }
}

# Revoke role: UpdateItem with the §17.2.d attribute and ReturnValues conditions. ttl must not be in the list.
run "u10_lambda_revoke_conditions_match_section_17_2d" {
  command = plan

  assert {
    condition     = jsonencode(sort(jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement[1].Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"])) == jsonencode(sort(["accountId", "sid", "revokedAt", "serverRevokeState", "pendingRevoke"]))
    error_message = "Revoke UpdateItem attributes must be exactly accountId, sid, revokedAt, serverRevokeState, pendingRevoke (ttl excluded, §17.2.d)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement[1].Condition.StringEquals["dynamodb:ReturnValues"] == ["NONE"]
    error_message = "Revoke UpdateItem must require ReturnValues NONE (§17.2.d)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement[1].Condition.Null["dynamodb:Attributes"] == "false"
    error_message = "Revoke UpdateItem must require dynamodb:Attributes to be present (Null = false), so the attribute allow-list cannot pass vacuously."
  }

  assert {
    condition     = !contains(jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement[1].Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], "ttl")
    error_message = "ttl must never be writable by the revoke role (§17.2.d)."
  }
}

# Snapshot read: account-status reads only revokedAfter (N2, M-19, MUST).
run "u10_lambda_snapshot_read_limited_to_revoked_after" {
  command = plan

  assert {
    condition     = jsonencode(sort(jsondecode(output.u10_lambda_policy_json["snapshot_read"]).Statement[1].Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"])) == jsonencode(sort(["accountId", "revokedAfter"]))
    error_message = "Snapshot read account-status GetItem must be limited to accountId and revokedAfter (N2, M-19, F1)."
  }

  assert {
    condition     = jsondecode(output.u10_lambda_policy_json["snapshot_read"]).Statement[1].Condition.Null["dynamodb:Attributes"] == "false"
    error_message = "Snapshot read account-status GetItem must require a projection (Null dynamodb:Attributes = false). Without it a full-row read is allowed (F1)."
  }
}

# CloudWatch Logs: each role writes only to its own /aws/lambda/<function> log group.
run "u10_lambda_logs_scoped_to_own_log_group" {
  command = plan

  assert {
    condition     = alltrue([for k, fn in local.u10_lambda_functions : jsondecode(output.u10_lambda_policy_json[k]).Statement[0].Resource == ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/${fn}:*"] && jsondecode(output.u10_lambda_policy_json[k]).Statement[0].Action == ["logs:CreateLogStream", "logs:PutLogEvents"]])
    error_message = "Each role's log statement must allow only CreateLogStream and PutLogEvents on its own /aws/lambda/<function>:* group."
  }
}

# M-20 (RPL-448, OWNER_GATE, revoke-retry.tf). Gated by revoke_retry_enabled (default false). Stub only.
run "revoke_retry_off_by_default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_scheduler_schedule.revoke_retry) == 0 && length(aws_lambda_function.revoke_retry) == 0 && length(aws_iam_role.revoke_retry) == 0 && length(aws_iam_role_policy.revoke_retry) == 0 && length(aws_cloudwatch_log_group.revoke_retry) == 0 && length(aws_iam_role.revoke_retry_scheduler) == 0 && length(aws_iam_role_policy.revoke_retry_scheduler) == 0
    error_message = "With revoke_retry_enabled = false (default), no schedule, Lambda, retry role, log group or scheduler role may be planned."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.revoke_retry_errors) == 0 && length(aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed) == 0 && length(aws_cloudwatch_metric_alarm.revoke_retry_missed) == 0
    error_message = "With revoke_retry_enabled = false (default), no M-20 alarm may be planned."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.name] == ["pending-revoke-index"] && output.revoke_retry_function_arn == null && !strcontains(output.u10_lambda_policy_json["oauth"], "pending-revoke-index")
    error_message = "Default: no new index (only pending-revoke-index), no function ARN, and the OAuth policy must not reference the revocation index."
  }
}

run "revoke_retry_enabled_creates_schedule_every_15_minutes" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = length(aws_scheduler_schedule.revoke_retry) == 1 && aws_scheduler_schedule.revoke_retry[0].schedule_expression == "rate(15 minutes)" && aws_scheduler_schedule.revoke_retry[0].flexible_time_window[0].mode == "OFF"
    error_message = "Enabled: exactly one EventBridge Scheduler schedule, rate(15 minutes) (placeholder, O-7), flexible window OFF."
  }

  assert {
    condition     = aws_scheduler_schedule.revoke_retry[0].target[0].retry_policy[0].maximum_event_age_in_seconds == 900 && aws_scheduler_schedule.revoke_retry[0].target[0].retry_policy[0].maximum_retry_attempts == 2
    error_message = "Enabled: event age 900 s and 2 retry attempts (both placeholders, O-7 unresolved)."
  }

  assert {
    condition     = aws_lambda_function.revoke_retry[0].function_name == "dev-platform-snapshot-revoke-retry" && aws_lambda_function.revoke_retry[0].handler == "revoke_retry.handler" && aws_lambda_function.revoke_retry[0].runtime == "python3.12"
    error_message = "Enabled: the retry stub must use its own function name, the stub handler and python3.12."
  }

  assert {
    condition     = length(output.u10_lambda_role_arns) == 2 && contains(keys(output.u10_lambda_role_arns), "snapshot_revoke")
    error_message = "Enabled: the U-10 role set changes only by its own switches (oauth + snapshot_revoke). The retry stub has its own role, not a U-10 role."
  }

  assert {
    condition     = [for g in aws_dynamodb_table.snapshot_session_revocation.global_secondary_index : g.name] == ["pending-revoke-index"]
    error_message = "Enabled: no new GSI. The retry reuses pending-revoke-index."
  }
}

# Retry role: Query on pending-revoke-index only, UpdateItem on the table only, own log group. Boundary attached.
run "revoke_retry_role_is_dedicated_and_scoped" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = [for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Action if s.Sid == "PendingRevokeIndexQueryOnly"][0] == ["dynamodb:Query"] && [for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Resource if s.Sid == "PendingRevokeIndexQueryOnly"][0] == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-snapshot-session-revocation/index/pending-revoke-index"]
    error_message = "Retry role: Query only, on the pending-revoke-index ARN only."
  }

  assert {
    condition     = [for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Action if s.Sid == "RevocationTableUpdateOnly"][0] == ["dynamodb:UpdateItem"] && [for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Resource if s.Sid == "RevocationTableUpdateOnly"][0] == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-snapshot-session-revocation"]
    error_message = "Retry role: UpdateItem only, on the revocation table ARN only."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : alltrue([for a in s.Action : contains(["dynamodb:Query", "dynamodb:UpdateItem", "logs:CreateLogStream", "logs:PutLogEvents"], a)])])
    error_message = "Retry role may carry only Query, UpdateItem and own-log-group writes (no Scan, GetItem, Delete, or other actions)."
  }

  assert {
    condition     = aws_iam_role.revoke_retry[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda" && jsondecode(aws_iam_role_policy.revoke_retry[0].policy).Statement == jsondecode(output.revoke_retry_role_policy_json).Statement
    error_message = "Retry role must carry the dev-platform-lambda boundary, and its attached policy must match the reviewed output."
  }

  assert {
    condition     = !contains(flatten([for s in jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement : s.Action]), "dynamodb:Query") && flatten([for s in jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement : s.Action if s.Effect == "Allow" && startswith(s.Action[0], "dynamodb:")]) == ["dynamodb:UpdateItem"]
    error_message = "snapshot_revoke must stay UpdateItem-only (U-10, §9.6.1). Query goes to the retry role only."
  }
}

# Scheduler role may invoke exactly the retry function. No boundary: dev-platform-lambda would deny InvokeFunction.
run "revoke_retry_scheduler_role_can_only_invoke_that_function" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.revoke_retry_scheduler[0].policy).Statement == jsondecode(output.revoke_retry_scheduler_policy_json).Statement && length(jsondecode(aws_iam_role_policy.revoke_retry_scheduler[0].policy).Statement) == 1
    error_message = "Scheduler role policy must be a single statement, identical to the reviewed policy output."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.revoke_retry_scheduler[0].policy).Statement[0].Action == ["lambda:InvokeFunction"] && jsondecode(aws_iam_role_policy.revoke_retry_scheduler[0].policy).Statement[0].Resource == ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-snapshot-revoke-retry"]
    error_message = "Scheduler role may only lambda:InvokeFunction on the retry function ARN."
  }

  assert {
    condition     = jsondecode(aws_iam_role.revoke_retry_scheduler[0].assume_role_policy).Statement[0].Principal.Service == ["scheduler.amazonaws.com"] && aws_iam_role.revoke_retry_scheduler[0].permissions_boundary == null
    error_message = "Scheduler role must trust only scheduler.amazonaws.com and carry no permissions boundary."
  }
}

# OAuth policy is unchanged by the switch: no revocation-table or retry-index reference, enabled or not.
run "revoke_retry_leaves_oauth_policy_unchanged" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = !strcontains(output.u10_lambda_policy_json["oauth"], "pending-revoke-index") && !strcontains(output.u10_lambda_policy_json["oauth"], "snapshot-session-revocation") && !strcontains(output.u10_lambda_policy_json["oauth"], "revoke-retry")
    error_message = "OAuth policy must not reference the revocation table or any retry index (OAuth gets no change from M-20)."
  }
}

run "revoke_retry_alarms_exist_without_actions_by_default" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.revoke_retry_errors[0].namespace == "AWS/Lambda" && aws_cloudwatch_metric_alarm.revoke_retry_errors[0].metric_name == "Errors" && aws_cloudwatch_metric_alarm.revoke_retry_errors[0].threshold == 0 && aws_cloudwatch_metric_alarm.revoke_retry_errors[0].comparison_operator == "GreaterThanThreshold"
    error_message = "Errors alarm: AWS/Lambda Errors > 0."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed[0].namespace == "AWS/Scheduler" && aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed[0].metric_name == "InvocationsFailedToBeSentToTargetCount" && aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed[0].threshold == 0
    error_message = "Scheduler alarm: AWS/Scheduler InvocationsFailedToBeSentToTargetCount > 0."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.revoke_retry_missed[0].metric_name == "Invocations" && aws_cloudwatch_metric_alarm.revoke_retry_missed[0].evaluation_periods == 3 && aws_cloudwatch_metric_alarm.revoke_retry_missed[0].period == 900 && aws_cloudwatch_metric_alarm.revoke_retry_missed[0].threshold == 1 && aws_cloudwatch_metric_alarm.revoke_retry_missed[0].treat_missing_data == "breaching"
    error_message = "Missed-schedule alarm: Lambda Invocations < 1 over 3 x 15 minutes, missing data counts as breaching."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.revoke_retry_errors[0].alarm_actions) == 0 && length(aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed[0].alarm_actions) == 0 && length(aws_cloudwatch_metric_alarm.revoke_retry_missed[0].alarm_actions) == 0
    error_message = "Without revoke_retry_alarm_topic_arn the alarms must have no actions (no topic is created)."
  }
}

run "revoke_retry_alarm_actions_only_when_topic_set" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
    revoke_retry_alarm_topic_arn    = "arn:aws:sns:ap-northeast-2:111122223333:dev-ops-alerts"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.revoke_retry_errors[0].alarm_actions) == 1 && contains(aws_cloudwatch_metric_alarm.revoke_retry_errors[0].alarm_actions, "arn:aws:sns:ap-northeast-2:111122223333:dev-ops-alerts") && contains(aws_cloudwatch_metric_alarm.revoke_retry_scheduler_failed[0].alarm_actions, "arn:aws:sns:ap-northeast-2:111122223333:dev-ops-alerts") && contains(aws_cloudwatch_metric_alarm.revoke_retry_missed[0].alarm_actions, "arn:aws:sns:ap-northeast-2:111122223333:dev-ops-alerts")
    error_message = "When the existing topic ARN is set, every M-20 alarm must notify it."
  }
}

run "revoke_retry_alarm_topic_must_be_sns_arn" {
  command = plan

  variables {
    revoke_retry_alarm_topic_arn = "not-an-arn"
  }

  expect_failures = [var.revoke_retry_alarm_topic_arn]
}

run "revoke_retry_requires_snapshot_revoke_switch" {
  command = plan

  variables {
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  expect_failures = [var.revoke_retry_enabled]
}

# Missing boundary: the M-20 validation and the U-10 role precondition fail. Both expected.
run "revoke_retry_requires_permissions_boundary" {
  command = plan

  variables {
    u10_lambda_roles_enabled = { oauth = false, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    revoke_retry_enabled     = true
  }

  expect_failures = [var.revoke_retry_enabled, aws_iam_role.u10_lambda]
}

# MAJOR-1 (Delta review): the retry role's UpdateItem must carry the same attribute, Null and ReturnValues conditions
# as snapshot_revoke. ttl is never writable. Compared against the live snapshot_revoke policy, not a copied list.
run "revoke_retry_update_conditions_match_snapshot_revoke" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { oauth = true, mcp_resource = false, snapshot_revoke = true, snapshot_read = false }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    revoke_retry_enabled            = true
  }

  assert {
    condition     = length(length(try([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"] if s.Sid == "RevocationTableUpdateOnly"][0], [])) > 0 ? setsubtract(toset(try([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"] if s.Sid == "RevocationTableUpdateOnly"][0], [])), toset(try([for s in jsondecode(output.u10_lambda_policy_json["snapshot_revoke"]).Statement : s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"] if s.Sid == "SnapshotRevocationUpdateOnly"][0], []))) : toset(["missing"])) == 0
    error_message = "Retry role attribute list must exist and be equal to or a subset of the snapshot_revoke list (accountId, sid, revokedAt, serverRevokeState, pendingRevoke)."
  }

  assert {
    condition     = !contains(try([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"] if s.Sid == "RevocationTableUpdateOnly"][0], []), "ttl")
    error_message = "Retry role attribute list must not contain ttl (§17.2.d: ttl is never writable by the revoke path)."
  }

  assert {
    condition     = try([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Condition.Null["dynamodb:Attributes"] if s.Sid == "RevocationTableUpdateOnly"][0], "") == "false"
    error_message = "Retry role UpdateItem must carry Null dynamodb:Attributes = false (an absent projection must not vacuously pass ForAllValues)."
  }

  assert {
    condition     = try([for s in jsondecode(output.revoke_retry_role_policy_json).Statement : s.Condition.StringEquals["dynamodb:ReturnValues"] if s.Sid == "RevocationTableUpdateOnly"][0], []) == ["NONE"]
    error_message = "Retry role UpdateItem must require dynamodb:ReturnValues = NONE."
  }
}
