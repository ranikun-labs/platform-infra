# RPL-636: Gateway internal secret read from SSM (one valueFrom). Mock provider, no AWS call.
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
    secrets                = { PLATFORM_GATEWAY_INTERNAL_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef", PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef" }
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef", "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef"]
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
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"]
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  gateway_preserve = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-gateway" }
  core_preserve    = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-core" }
}

run "off_keeps_the_gateway_secret_references" {
  command = plan

  assert {
    condition     = output.gateway_container_secrets == var.gateway_runtime.secrets
    error_message = "Off must keep every Gateway secret reference exactly as gateway_runtime.secrets."
  }
  assert {
    condition     = output.core_container_secrets == var.core_runtime.secrets
    error_message = "Off must not touch Core secrets."
  }
}

run "on_changes_only_the_internal_secret_valuefrom" {
  command = plan
  variables {
    gateway_execution_ssm_enabled     = true
    gateway_internal_from_ssm_enabled = true
  }

  assert {
    condition     = output.gateway_container_secrets["PLATFORM_GATEWAY_INTERNAL_SECRET"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal"
    error_message = "On must point PLATFORM_GATEWAY_INTERNAL_SECRET at the SSM parameter."
  }
  assert {
    condition     = output.gateway_container_secrets["PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET"] == var.gateway_runtime.secrets["PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET"]
    error_message = "On must keep every other Gateway secret reference."
  }
  assert {
    condition     = length(output.gateway_container_secrets) == length(var.gateway_runtime.secrets)
    error_message = "On must not add or remove any secret key."
  }
  assert {
    condition     = output.core_container_secrets == var.core_runtime.secrets
    error_message = "On must not change Core secrets."
  }
}

run "refused_without_the_execution_switch" {
  command = plan
  variables {
    gateway_internal_from_ssm_enabled = true
  }
  expect_failures = [var.gateway_internal_from_ssm_enabled]
}

run "refused_when_the_key_is_missing" {
  command = plan
  variables {
    gateway_execution_ssm_enabled     = true
    gateway_internal_from_ssm_enabled = true
    gateway_runtime = {
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-jwt-abcdef"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.gateway_internal_from_ssm_enabled]
}

# The execution switch alone does not change the Gateway secret reference.
run "execution_switch_alone_keeps_the_secret_reference" {
  command = plan
  variables {
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition     = output.gateway_container_secrets == var.gateway_runtime.secrets
    error_message = "The execution switch must not change which secret the container reads."
  }
}

# Wiring and parameter name are checked in the source (module internals are not addressable from a test).
run "wiring_and_parameter_name_match_their_sources" {
  command = plan
  variables {
    gateway_execution_ssm_enabled     = true
    gateway_internal_from_ssm_enabled = true
  }

  assert {
    condition = (
      var.gateway_internal_from_ssm_enabled &&
      length(regexall("merge\\(var\\.gateway_runtime\\.secrets, local\\.gateway_dual_secrets, local\\.gateway_internal_secret_override\\)", file("services.tf"))) == 1 &&
      strcontains(file("gateway-execution-ssm.tf"), "parameter/ranikun/dev/shared/gateway-internal") &&
      strcontains(file("gateway-internal-ssm.tf"), "parameter/ranikun/dev/shared/gateway-internal")
    )
    error_message = "The Gateway secret override must be the only change in services.tf, and use the same parameter as the execution grant."
  }
}
