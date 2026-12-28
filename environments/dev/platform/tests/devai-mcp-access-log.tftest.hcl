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

# RPL-450 MCP access log (devai-mcp-access-log.tf). Mock provider only: plan, no AWS call.
# Off must change nothing. On must log only the fixed fields and never an identifying field.

run "mcp_access_log_off_changes_nothing" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.devai_mcp_access) == 0 && length(aws_apigatewayv2_stage.devai_mcp_default[0].access_log_settings) == 0
    error_message = "Access log switch off (default): no log group and no access_log_settings on the MCP stage."
  }
}

run "mcp_access_log_without_mcp_creates_nothing" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = false
    devai_mcp_access_log_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.devai_mcp_access) == 0 && length(aws_apigatewayv2_api.devai_mcp) == 0
    error_message = "The access log needs the MCP domain switch: with it off nothing is created."
  }
}

run "mcp_access_log_on_sets_only_mcp_stage" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_access_log_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.devai_mcp_access) == 1 && aws_cloudwatch_log_group.devai_mcp_access[0].retention_in_days == 14
    error_message = "Switch on: one MCP access log group with 14-day retention."
  }

  assert {
    condition     = aws_cloudwatch_log_group.devai_mcp_access[0].name == "/aws/apigateway/test-dev-devai-mcp-domains"
    error_message = "The log group name must follow /aws/apigateway/<name_prefix>-devai-mcp-domains."
  }

  assert {
    condition     = length(aws_apigatewayv2_stage.devai_mcp_default[0].access_log_settings) == 1
    error_message = "Switch on: exactly one access_log_settings block on the MCP stage."
  }

  assert {
    condition     = alltrue([for s in aws_apigatewayv2_stage.devai_oauth_default : length(s.access_log_settings) == 0]) && alltrue([for s in aws_apigatewayv2_stage.devai_default : length(s.access_log_settings) == 0])
    error_message = "The OAuth and api HTTP APIs must not get an access log from this switch."
  }
}

run "mcp_access_log_format_is_the_fixed_field_set" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_access_log_enabled = true
  }

  # Whole map with values, not only the keys: a changed variable name would otherwise pass.
  assert {
    condition = jsonencode(jsondecode(aws_apigatewayv2_stage.devai_mcp_default[0].access_log_settings[0].format)) == jsonencode({
      requestTime       = "$context.requestTime"
      requestId         = "$context.requestId"
      status            = "$context.status"
      routeKey          = "$context.routeKey"
      integrationStatus = "$context.integrationStatus"
      functionStatus    = "$context.integration.status"
      responseLatency   = "$context.responseLatency"
    })
    error_message = "The access log must record exactly these 7 fields with these variables (requestId included, nothing else)."
  }
}

# Enabling the log must not change the MCP stage throttle (defaults: rate 10, burst 20).
run "mcp_access_log_keeps_mcp_throttle" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_access_log_enabled = true
  }

  assert {
    condition     = aws_apigatewayv2_stage.devai_mcp_default[0].default_route_settings[0].throttling_rate_limit == 10 && aws_apigatewayv2_stage.devai_mcp_default[0].default_route_settings[0].throttling_burst_limit == 20
    error_message = "The MCP stage throttle must stay at the shared defaults (rate 10, burst 20) when the access log is on."
  }
}

run "mcp_access_log_format_has_no_identifying_field" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_access_log_enabled = true
  }

  assert {
    condition     = length(regexall("extendedRequestId|identity|authorizer|userAgent|queryString|\\$context\\.ip|\\$context\\.path|\\$context\\.domainName|accountId|\\$context\\.apiId", aws_apigatewayv2_stage.devai_mcp_default[0].access_log_settings[0].format)) == 0
    error_message = "The access log format must not contain IP, account, identity, token, query, real path, User-Agent or extendedRequestId. requestId is allowed (AWS minimum field)."
  }
}
