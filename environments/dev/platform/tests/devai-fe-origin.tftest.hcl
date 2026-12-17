# RPL-537: DevAI FE origin wiring. Core DEV_AI_FE_ORIGIN, Gateway PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN,
# PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED=false, and the devai_fe_origin validation rejects.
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
    image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                = 256
    memory             = 512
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
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                = 256
    memory             = 512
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
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  carelog_enrollment_origin            = "https://dev-carelog.dev.internal:8443"
  carelog_claims_origin                = "https://dev-carelog.dev.internal:8443"
  carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev"]
  core_truststore = {
    trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
  }
  dev_dual_auth = {
    enabled                            = true
    redis_tls_enabled                  = false
    jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
    finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
    carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
    product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
  }
}

run "devai_origin_sets_core_and_gateway_env" {
  command = plan
  variables {
    devai_fe_origin = "https://devai.ranikunlabs.com"
  }
  assert {
    condition     = output.core_container_environment["DEV_AI_FE_ORIGIN"] == "https://devai.ranikunlabs.com"
    error_message = "Core must receive DEV_AI_FE_ORIGIN from devai_fe_origin when dual-auth is on."
  }
  assert {
    condition     = output.gateway_container_environment["PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN"] == "https://devai.ranikunlabs.com"
    error_message = "Gateway must receive PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN from devai_fe_origin when dual-auth is on."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED"] == "false"
    error_message = "DevAI consent-confirm must be pinned to false in DEV dual-auth Core."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_AUTH_ENABLED"] == "true"
    error_message = "The DevAI keys must sit in the same dual-auth Core map as PLATFORM_IDENTITY_AUTH_ENABLED."
  }
}

run "devai_origin_empty_omits_origin_keys" {
  command = plan
  variables {
    devai_fe_origin = ""
  }
  assert {
    condition     = !contains(keys(output.core_container_environment), "DEV_AI_FE_ORIGIN")
    error_message = "Empty devai_fe_origin must not emit DEV_AI_FE_ORIGIN."
  }
  assert {
    condition     = !contains(keys(output.gateway_container_environment), "PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN")
    error_message = "Empty devai_fe_origin must not emit the Gateway DevAI CORS key."
  }
  assert {
    condition     = output.core_container_environment["PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED"] == "false"
    error_message = "The consent-confirm key stays false even when no origin is set."
  }
}

run "devai_origin_absent_when_dual_auth_off" {
  command = plan
  variables {
    devai_fe_origin                      = ""
    dev_dual_auth                        = { enabled = false }
    carelog_registration_allowed_origins = []
  }
  assert {
    condition     = !contains(keys(output.core_container_environment), "PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED") && !contains(keys(output.core_container_environment), "DEV_AI_FE_ORIGIN")
    error_message = "With dual-auth off the DevAI keys must not be planned."
  }
}

run "devai_origin_rejects_dual_auth_off" {
  command = plan
  variables {
    devai_fe_origin                      = "https://devai.ranikunlabs.com"
    dev_dual_auth                        = { enabled = false }
    carelog_registration_allowed_origins = []
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_trailing_slash" {
  command = plan
  variables {
    devai_fe_origin = "https://devai.ranikunlabs.com/"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_path" {
  command = plan
  variables {
    devai_fe_origin = "https://devai.ranikunlabs.com/app"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_wildcard" {
  command = plan
  variables {
    devai_fe_origin = "https://*.ranikunlabs.com"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_plain_http" {
  command = plan
  variables {
    devai_fe_origin = "http://devai.ranikunlabs.com"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_userinfo_and_query" {
  command = plan
  variables {
    devai_fe_origin = "https://user@devai.ranikunlabs.com?x=1"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_port_zero" {
  command = plan
  variables {
    devai_fe_origin = "https://devai.ranikunlabs.com:0"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_userinfo" {
  command = plan
  variables {
    devai_fe_origin = "https://user@devai.ranikunlabs.com"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_query_only" {
  command = plan
  variables {
    devai_fe_origin = "https://devai.ranikunlabs.com?x=1"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_comma_separated_list" {
  command = plan
  variables {
    devai_fe_origin = "https://a.example.com,https://b.example.com"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_rejects_space_separated_list" {
  command = plan
  variables {
    devai_fe_origin = "https://a.example.com https://b.example.com"
  }
  expect_failures = [var.devai_fe_origin]
}

run "devai_origin_empty_dual_off_gateway_key_absent" {
  command = plan
  variables {
    devai_fe_origin                      = ""
    dev_dual_auth                        = { enabled = false }
    carelog_registration_allowed_origins = []
  }
  assert {
    condition     = !contains(keys(output.gateway_container_environment), "PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN")
    error_message = "With dual-auth off and an empty devai_fe_origin, the Gateway DevAI CORS key must be absent."
  }
}
