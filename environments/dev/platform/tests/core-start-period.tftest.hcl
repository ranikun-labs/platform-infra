# RPL-504: Core start grace. Mock provider, no AWS call.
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
    secrets                = { TEST_SECRET = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-core-abcdef" }
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 120 }
    log_retention_days     = 7
  }
}

run "null_keeps_the_runtime_health_check" {
  command = plan

  assert {
    condition     = jsonencode(local.core_health_check) == jsonencode(var.core_runtime.health_check)
    error_message = "Unset must keep core_runtime.health_check unchanged."
  }
}

run "set_replaces_only_start_period" {
  command = plan
  variables {
    core_health_check_start_period = 300
  }

  assert {
    condition     = local.core_health_check.start_period == 300
    error_message = "start_period must be the pinned value."
  }
  assert {
    condition = jsonencode({ for k, v in local.core_health_check : k => v if k != "start_period" }) == jsonencode({
      command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3
    })
    error_message = "The other health check values must not change."
  }
  assert {
    condition     = jsonencode(output.core_container_secrets) == jsonencode(var.core_runtime.secrets) && length(output.core_container_secrets) == 1
    error_message = "Core secret references must not change."
  }
  # Module internals are not addressable from a test, so the wiring is checked in the source.
  assert {
    condition = local.core_health_check != null && alltrue([for p in [
      "health_check\\s+= local\\.core_health_check\\n",
      "health_check\\s+= var\\.gateway_runtime\\.health_check\\n",
      "image\\s+= var\\.core_runtime\\.image\\n",
    ] : length(regexall(p, file("services.tf"))) == 1])
    error_message = "Only Core may use the start grace; the Core image stays the runtime input and Gateway keeps its own health check."
  }
}

run "zero_is_a_value_not_unset" {
  command = plan
  variables {
    core_health_check_start_period = 0
  }
  assert {
    condition     = local.core_health_check.start_period == 0
    error_message = "0 must be used as given."
  }
}

run "rejects_more_than_the_ecs_limit" {
  command = plan
  variables {
    core_health_check_start_period = 301
  }
  expect_failures = [var.core_health_check_start_period]
}

run "rejects_negative" {
  command = plan
  variables {
    core_health_check_start_period = -1
  }
  expect_failures = [var.core_health_check_start_period]
}
