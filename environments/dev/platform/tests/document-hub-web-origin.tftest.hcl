# RPL-633: web origin guard for the document hub web routes. Mock provider, plan only. No AWS call.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  beta_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda"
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

run "off_without_origin_passes_and_creates_no_guard" {
  command = plan
  assert {
    condition     = length(terraform_data.document_hub_web_origin) == 0
    error_message = "With the web routes off the origin guard must not exist, and an empty origin must not change the plan."
  }
}

run "on_without_origin_is_refused" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
  }
  expect_failures = [terraform_data.document_hub_web_origin[0]]
}

run "on_wildcard_is_refused" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "*"
  }
  expect_failures = [terraform_data.document_hub_web_origin[0]]
}

run "on_http_is_refused" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "http://devai.ranikunlabs.com"
  }
  expect_failures = [terraform_data.document_hub_web_origin[0]]
}

run "on_trailing_slash_is_refused" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "https://devai.ranikunlabs.com/"
  }
  expect_failures = [terraform_data.document_hub_web_origin[0]]
}

run "on_two_addresses_is_refused" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "https://devai.ranikunlabs.com,https://example.com"
  }
  expect_failures = [terraform_data.document_hub_web_origin[0]]
}

run "on_exact_origin_passes" {
  command = plan
  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "https://devai.ranikunlabs.com"
  }
  assert {
    condition     = length(terraform_data.document_hub_web_origin) == 1
    error_message = "With the web routes on and the exact approved origin the guard must pass."
  }
}
