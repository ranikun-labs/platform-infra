# RPL-633: the mcp_resource role gets its own ceiling only when its ARN is set. Mock provider, plan only. No AWS call.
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

run "null_keeps_the_shared_ceiling" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { mcp_resource = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    error_message = "Without mcp_resource_permissions_boundary_arn the role must keep the shared ceiling."
  }
}

run "own_ceiling_only_for_mcp_role" {
  command = plan

  variables {
    u10_lambda_roles_enabled              = { mcp_resource = true, oauth = true }
    lambda_permissions_boundary_arn       = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    mcp_resource_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-mcp-resource"
    mcp_document_hub_invoke_enabled       = true
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-mcp-resource"
    error_message = "The mcp_resource role must use its own ceiling."
  }
  assert {
    condition     = aws_iam_role.u10_lambda["oauth"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    error_message = "The oauth role must keep the shared ceiling."
  }
}

run "switch_on_without_direct_arn_uses_the_computed_ceiling" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { mcp_resource = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    mcp_document_hub_invoke_enabled = true
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-mcp-resource"
    error_message = "With the switch on and no direct ARN, the MCP role must get the ceiling built from aws_account_id."
  }
}
