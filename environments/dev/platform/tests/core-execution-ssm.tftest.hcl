# RPL-636: Core execution role switch to the SSM-aware boundary. Mock provider, no AWS call.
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
    secrets                = {}
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"]
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  gateway_preserve = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-gateway" }
  core_preserve    = { execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/old-core" }
}

run "off_keeps_the_current_core_boundary_and_grants" {
  command = plan

  assert {
    condition     = local.core_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/old-core"
    error_message = "Off must keep the core_preserve boundary."
  }
  assert {
    condition     = local.core_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"])
    error_message = "Off must not add any readable ARN to Core."
  }
  assert {
    condition     = length(local.core_execution_ssm_arns) == 0
    error_message = "Off must produce no SSM ARN."
  }
}

run "on_changes_only_the_core_boundary_and_one_parameter" {
  command = plan
  variables {
    core_execution_ssm_enabled = true
  }

  assert {
    condition     = local.core_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-execution-ssm"
    error_message = "On must use the SSM-aware Core boundary."
  }
  assert {
    condition = local.core_container_execution == toset([
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password",
    ])
    error_message = "On must keep the old secret and add exactly the Redis password parameter ARN."
  }
  assert {
    condition     = output.core_container_secrets == var.core_runtime.secrets
    error_message = "On must not change the Core container secret references."
  }
  assert {
    condition     = local.gateway_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef"])
    error_message = "Core switch on must not change Gateway grants."
  }
  assert {
    condition     = local.gateway_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/old-gateway"
    error_message = "Core switch on must not change the Gateway boundary."
  }
}

run "gateway_switch_does_not_affect_core" {
  command = plan
  variables {
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition     = local.core_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/old-core"
    error_message = "Gateway switch on must keep the Core boundary from core_preserve."
  }
  assert {
    condition     = local.core_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"])
    error_message = "Gateway switch on must not add any Core grant."
  }
}

run "both_switches_on_keep_one_parameter_per_service" {
  command = plan
  variables {
    core_execution_ssm_enabled    = true
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition     = local.core_execution_boundary_arn != local.gateway_execution_boundary_arn
    error_message = "Core and Gateway must use their own boundaries."
  }
  assert {
    condition = local.gateway_container_execution == toset([
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal",
    ])
    error_message = "Gateway grants must stay exactly as the Gateway switch defines them."
  }
  assert {
    condition     = !contains(local.gateway_container_execution, "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password")
    error_message = "Gateway must not be able to read the Core Redis password parameter."
  }
  assert {
    condition     = !contains(local.core_container_execution, "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal")
    error_message = "Core must not be able to read the Gateway parameter."
  }
}

run "three_switches_on_do_not_mix" {
  command = plan
  variables {
    core_execution_ssm_enabled        = true
    gateway_execution_ssm_enabled     = true
    gateway_internal_from_ssm_enabled = true
  }

  assert {
    condition     = local.gateway_container_secrets["PLATFORM_GATEWAY_INTERNAL_SECRET"] == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal"
    error_message = "Gateway internal secret must point at its own SSM parameter when its switch is on."
  }
  assert {
    condition     = !contains(keys(local.core_container_secrets), "PLATFORM_GATEWAY_INTERNAL_SECRET")
    error_message = "Core task must not carry the Gateway internal secret reference."
  }
  assert {
    condition     = local.core_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-execution-ssm" && local.gateway_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-execution-ssm"
    error_message = "Each service must keep its own SSM-aware boundary name when all switches are on."
  }
  assert {
    condition     = local.core_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/redis/password"]) && local.gateway_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal"])
    error_message = "Core and Gateway read grants must stay separate with all three switches on."
  }
}

# Module internals are not addressable from a test, so the wiring and the boundary name are checked in the source.
run "wiring_and_boundary_name_match_their_sources" {
  command = plan
  variables {
    core_execution_ssm_enabled = true
  }

  assert {
    condition = (
      var.core_execution_ssm_enabled &&
      length(regexall("execution_permissions_boundary_arn\\s+= local\\.core_execution_boundary_arn\\n", file("services.tf"))) == 1 &&
      length(regexall("setunion\\(var\\.core_runtime\\.execution_secret_arns, toset\\(values\\(local\\.core_dual_secrets\\)\\), local\\.core_execution_ssm_arns\\)", file("services.tf"))) == 1
    )
    error_message = "Core must wire its switched boundary and its own SSM ARNs into the Core module."
  }
  assert {
    condition     = strcontains(file("../release-boundaries/ecs-execution.tf"), "core    = \"${basename(local.core_execution_boundary_arn)}\"")
    error_message = "The Core boundary name must match the one created by release-boundaries."
  }
}
