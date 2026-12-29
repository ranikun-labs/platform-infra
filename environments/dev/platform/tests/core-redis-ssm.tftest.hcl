# RPL-636: Core Redis password read from SSM (one valueFrom). Mock provider, no AWS call.
# Mirrors gateway-execution-ssm.tftest.hcl and also checks that the two switches do not affect each other.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "ranikun-platform-dev"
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
    secrets                = { PLATFORM_GATEWAY_INTERNAL_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef" }
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef"]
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
    secrets                = { PLATFORM_IDENTITY_REDIS_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-redis-abcdef", PLATFORM_IDENTITY_JWT_SECRET_KEY = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef" }
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-redis-abcdef", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef"]
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  gateway_preserve = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-gateway" }
  core_preserve    = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-core" }
}


run "off_keeps_the_core_secret_references" {
  command = plan

  assert {
    condition     = output.core_container_secrets == var.core_runtime.secrets
    error_message = "Off must keep every Core secret reference exactly as core_runtime.secrets."
  }
  assert {
    condition     = length(local.core_execution_ssm_arns) == 0
    error_message = "Off must not add the SSM parameter to the Core execution role."
  }
}

run "on_changes_only_the_redis_password_valuefrom" {
  command = plan
  variables {
    core_execution_ssm_enabled  = true
    core_redis_from_ssm_enabled = true
  }

  assert {
    condition     = output.core_container_secrets["PLATFORM_IDENTITY_REDIS_PASSWORD"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password"
    error_message = "On must point PLATFORM_IDENTITY_REDIS_PASSWORD at the SSM parameter."
  }
  assert {
    condition     = output.core_container_secrets["PLATFORM_IDENTITY_JWT_SECRET_KEY"] == var.core_runtime.secrets["PLATFORM_IDENTITY_JWT_SECRET_KEY"]
    error_message = "On must not change any other Core secret reference."
  }
  assert {
    condition     = length(output.core_container_secrets) == length(var.core_runtime.secrets)
    error_message = "On must not add or remove any Core secret key."
  }
  assert {
    condition     = output.gateway_container_secrets == var.gateway_runtime.secrets
    error_message = "The Core switch must not change any Gateway secret reference."
  }
}

run "refused_without_the_execution_switch" {
  command = plan
  variables {
    core_redis_from_ssm_enabled = true
  }

  expect_failures = [var.core_redis_from_ssm_enabled]
}

run "refused_when_the_key_is_missing" {
  command = plan
  variables {
    core_execution_ssm_enabled  = true
    core_redis_from_ssm_enabled = true
    core_runtime = {
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { PLATFORM_IDENTITY_JWT_SECRET_KEY = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  expect_failures = [var.core_redis_from_ssm_enabled]
}

run "dual_auth_on_changes_only_the_redis_password" {
  command = plan
  variables {
    core_execution_ssm_enabled           = true
    core_redis_from_ssm_enabled          = true
    carelog_enrollment_origin            = "https://dev-carelog.dev.internal:8443"
    carelog_claims_origin                = "https://dev-carelog.dev.internal:8443"
    carelog_registration_allowed_origins = ["https://carelog-fe-dev.ranikunlabs.workers.dev"]
    core_truststore = {
      trust_init_image   = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core-trust-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core-trust-init"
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
        PLATFORM_IDENTITY_REDIS_PASSWORD      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-redis-abcdef"
        PLATFORM_IDENTITY_DATASOURCE_USERNAME = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-user-AbCdEf"
        PLATFORM_IDENTITY_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-db-password-AbCdEf"
        PLATFORM_IDENTITY_JWT_SECRET_KEY      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform-jwt-AbCdEf"
      }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
    dev_dual_auth = {
      enabled                            = true
      redis_tls_enabled                  = false
      jwt_signing_key_secret_arn         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-reference-signing-AbCdEf"
      finance_trusted_context_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
      carelog_enrollment_secret_arn      = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
      product_claims_secret_arn          = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf"
    }
    gateway_runtime = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
      cpu                = 256
      memory             = 512
      environment = {
        PLATFORM_GATEWAY_CARELOG_BE_URI   = "http://dev-carelog.dev.internal:8080"
        PLATFORM_GATEWAY_REDIS_HOST       = "valkey.dev.internal"
        PLATFORM_GATEWAY_REDIS_PORT       = "6379"
        PLATFORM_GATEWAY_REDIS_KEY_PREFIX = "dev"
      }
      secrets = {
        PLATFORM_GATEWAY_INTERNAL_SECRET         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef"
        PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef"
      }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  assert {
    condition     = output.core_container_secrets["PLATFORM_IDENTITY_REDIS_PASSWORD"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password"
    error_message = "With dual auth on, the Redis password must be the SSM parameter only."
  }
  assert {
    condition     = alltrue([for k, v in var.core_runtime.secrets : k == "PLATFORM_IDENTITY_REDIS_PASSWORD" || output.core_container_secrets[k] == v])
    error_message = "With dual auth on, every other Core runtime secret must keep its reference."
  }
  assert {
    condition     = output.core_container_secrets["PLATFORM_IDENTITY_PRODUCT_CLAIMS_SERVICE_SECRET"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-claims-AbCdEf" && output.core_container_secrets["PLATFORM_IDENTITY_CARELOG_ENROLLMENT_CREDENTIAL"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-enrollment-AbCdEf"
    error_message = "Core dual-auth secrets must keep their Secrets Manager references."
  }
  assert {
    condition     = output.gateway_container_secrets["PLATFORM_GATEWAY_INTERNAL_SECRET"] == var.gateway_runtime.secrets["PLATFORM_GATEWAY_INTERNAL_SECRET"] && output.gateway_container_secrets["PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET"] == var.gateway_runtime.secrets["PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET"]
    error_message = "The Core switch must not change any Gateway secret reference."
  }
  assert {
    condition     = length(output.core_container_secrets) == length(var.core_runtime.secrets) + 3
    error_message = "Core must keep its runtime keys plus the three dual-auth keys, nothing added or removed."
  }
}

# m2: all four switches on. Each service changes only its own key.
run "all_four_switches_on_change_only_each_own_key" {
  command = plan
  variables {
    core_execution_ssm_enabled        = true
    gateway_execution_ssm_enabled     = true
    gateway_internal_from_ssm_enabled = true
    core_redis_from_ssm_enabled       = true
  }

  assert {
    condition     = output.core_container_secrets["PLATFORM_IDENTITY_REDIS_PASSWORD"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password" && alltrue([for k, v in var.core_runtime.secrets : k == "PLATFORM_IDENTITY_REDIS_PASSWORD" || output.core_container_secrets[k] == v]) && length(output.core_container_secrets) == length(var.core_runtime.secrets)
    error_message = "With all four switches on, Core must change only PLATFORM_IDENTITY_REDIS_PASSWORD."
  }
  assert {
    condition     = output.gateway_container_secrets["PLATFORM_GATEWAY_INTERNAL_SECRET"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal" && alltrue([for k, v in var.gateway_runtime.secrets : k == "PLATFORM_GATEWAY_INTERNAL_SECRET" || output.gateway_container_secrets[k] == v]) && length(output.gateway_container_secrets) == length(var.gateway_runtime.secrets)
    error_message = "With all four switches on, Gateway must change only PLATFORM_GATEWAY_INTERNAL_SECRET."
  }
  assert {
    condition     = setsubtract(local.core_container_execution, toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password"])) == toset(var.core_runtime.execution_secret_arns)
    error_message = "Core execution must hold its old secret and only the Redis parameter."
  }
  assert {
    condition     = setsubtract(local.gateway_container_execution, toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal"])) == toset(var.gateway_runtime.execution_secret_arns)
    error_message = "Gateway execution must hold its old secret and only the internal parameter."
  }
}

# m2: permission switches only. Secret references stay exactly as before.
run "permission_switches_only_keep_the_secret_references" {
  command = plan
  variables {
    core_execution_ssm_enabled    = true
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition     = output.core_container_secrets == var.core_runtime.secrets
    error_message = "Permission switches alone must keep every Core secret reference."
  }
  assert {
    condition     = output.gateway_container_secrets == var.gateway_runtime.secrets
    error_message = "Permission switches alone must keep every Gateway secret reference."
  }
}
