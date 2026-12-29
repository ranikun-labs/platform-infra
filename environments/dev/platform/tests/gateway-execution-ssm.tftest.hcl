# RPL-636: Gateway execution role switch to the SSM-aware boundary. Mock provider, no AWS call.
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

run "off_keeps_the_current_boundary_and_grants" {
  command = plan

  assert {
    condition     = local.gateway_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/old-gateway"
    error_message = "Off must keep the gateway_preserve boundary."
  }
  assert {
    condition     = local.gateway_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef"])
    error_message = "Off must not add any readable ARN."
  }
}

run "on_changes_only_the_gateway_boundary_and_one_parameter" {
  command = plan
  variables {
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition     = local.gateway_execution_boundary_arn == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-execution-ssm"
    error_message = "On must use the SSM-aware Gateway boundary."
  }
  assert {
    condition = local.gateway_container_execution == toset([
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-internal-abcdef",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/gateway-internal",
    ])
    error_message = "On must keep the old secret and add exactly one parameter ARN."
  }
  assert {
    condition     = output.gateway_container_secrets == var.gateway_runtime.secrets && length(output.core_container_secrets) == 0
    error_message = "On must not change the container secret references."
  }
  assert {
    condition     = local.core_container_execution == toset(["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef"])
    error_message = "On must not change Core grants."
  }
}

# Module internals are not addressable from a test, so the wiring is checked in the source.
run "wiring_and_boundary_name_match_their_sources" {
  command = plan
  variables {
    gateway_execution_ssm_enabled = true
  }

  assert {
    condition = (
      var.gateway_execution_ssm_enabled &&
      length(regexall("execution_permissions_boundary_arn\\s+= local\\.gateway_execution_boundary_arn\\n", file("services.tf"))) == 1 &&
      length(regexall("execution_permissions_boundary_arn\\s+= local\\.core_execution_boundary_arn\\n", file("services.tf"))) == 1
    )
    error_message = "Only the Gateway module may use the Gateway switched boundary; Core uses its own core_execution_ssm_enabled switch."
  }
  assert {
    condition     = strcontains(file("../release-boundaries/ecs-execution.tf"), "gateway = \"${basename(local.gateway_execution_boundary_arn)}\"")
    error_message = "The boundary name must match the one created by release-boundaries."
  }
}
