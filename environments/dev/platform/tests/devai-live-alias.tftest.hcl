# RPL-647: live alias and public route switch for the OAuth and MCP Lambdas (devai-live-alias.tf).
# Mock provider only: no AWS calls. The "two switches at once" guard reads AWS at plan time and is NOT covered here (NOT_RUN in the report).

mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/mock" }
  }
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
  lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  u10_lambda_roles_enabled        = { oauth = true, mcp_resource = true }
}

# Both public routes on, the scheduled drain on (as in dev-pinned.tfvars), no alias, no live switch.
run "default_off_keeps_public_uri_permissions_and_scheduler" {
  command = plan
  variables {
    devai_api_domains_enabled         = true
    devai_oauth_route_enabled         = true
    devai_mcp_domains_enabled         = true
    devai_mcp_route_enabled           = true
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    m20_revoke_retry_schedule_active  = true
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth/invocations"
    error_message = "With the live switch off the OAuth integration must call the unqualified function, byte for byte as before."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_mcp[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource/invocations"
    error_message = "With the live switch off the MCP integration must call the unqualified function, byte for byte as before."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_oauth) == 1 && aws_lambda_permission.devai_oauth[0].statement_id == "AllowDevaiOauthApi" && aws_lambda_permission.devai_oauth[0].qualifier == null && length(aws_lambda_permission.devai_mcp) == 1 && aws_lambda_permission.devai_mcp[0].statement_id == "AllowDevaiMcpApi" && aws_lambda_permission.devai_mcp[0].qualifier == null
    error_message = "Default: the old unqualified permissions stay, with the same statement IDs, and no qualifier."
  }

  assert {
    condition     = length(aws_lambda_alias.devai_oauth_live) == 0 && length(aws_lambda_alias.devai_mcp_live) == 0 && length(aws_lambda_permission.devai_oauth_live) == 0 && length(aws_lambda_permission.devai_mcp_live) == 0 && length(data.aws_lambda_alias.devai_oauth_live_exists) == 0 && length(data.aws_lambda_alias.devai_mcp_live_exists) == 0 && length(aws_lambda_function_event_invoke_config.m20_oauth_live) == 0
    error_message = "Default: no alias, no live permission, no AWS alias read and no live invoke config may be planned."
  }

  assert {
    condition     = aws_scheduler_schedule.m20[0].target[0].arn == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth" && jsonencode(jsondecode(aws_iam_role_policy.m20_scheduler[0].policy).Statement[0].Resource) == jsonencode(["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"])
    error_message = "Default: the scheduler target and its invoke right stay on the unqualified function."
  }
}

# Step 1 only: the alias is created; the public path does not change.
run "alias_only_creates_live_alias_and_keeps_public_path" {
  command = plan
  variables {
    devai_api_domains_enabled      = true
    devai_oauth_route_enabled      = true
    devai_mcp_domains_enabled      = true
    devai_mcp_route_enabled        = true
    devai_oauth_live_alias_version = 3
    devai_mcp_live_alias_version   = 5
  }

  assert {
    condition     = length(aws_lambda_alias.devai_oauth_live) == 1 && aws_lambda_alias.devai_oauth_live[0].name == "live" && aws_lambda_alias.devai_oauth_live[0].function_name == "dev-platform-oauth" && aws_lambda_alias.devai_oauth_live[0].function_version == "3"
    error_message = "Step 1 must create alias live of dev-platform-oauth at the given published version."
  }

  assert {
    condition     = aws_lambda_alias.devai_mcp_live[0].function_name == "dev-platform-mcp-resource" && aws_lambda_alias.devai_mcp_live[0].function_version == "5"
    error_message = "Step 1 for MCP must create alias live of dev-platform-mcp-resource."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth/invocations" && aws_apigatewayv2_integration.devai_mcp[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource/invocations" && length(aws_lambda_permission.devai_oauth_live) == 0 && length(aws_lambda_permission.devai_mcp_live) == 0
    error_message = "Alias alone must not change either integration or add a live permission."
  }
}

# Step 1 with the scheduler on: the :live right is allowed already, but the target stays on the unqualified ARN.
run "alias_only_scheduler_allows_live_but_targets_unqualified" {
  command = plan
  variables {
    devai_api_domains_enabled         = true
    devai_oauth_route_enabled         = true
    devai_oauth_live_alias_version    = 3
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    m20_revoke_retry_schedule_active  = true
  }

  assert {
    condition     = aws_scheduler_schedule.m20[0].target[0].arn == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth" && jsonencode(jsondecode(aws_iam_role_policy.m20_scheduler[0].policy).Statement[0].Resource) == jsonencode(["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth", "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live"])
    error_message = "Alias only: the scheduler role must allow both ARNs, and the target must stay on the unqualified function."
  }

  assert {
    condition     = length(aws_lambda_function_event_invoke_config.m20_oauth_live) == 0 && aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth/invocations"
    error_message = "Alias only: no live async config and the OAuth integration stays unqualified."
  }
}

# Step 2 for OAuth only: the URI moves to :live, the new :live permission exists, the old permission still exists.
run "oauth_live_route_moves_uri_and_keeps_old_permission" {
  command = plan
  variables {
    devai_api_domains_enabled         = true
    devai_oauth_route_enabled         = true
    devai_mcp_domains_enabled         = true
    devai_mcp_route_enabled           = true
    devai_oauth_live_alias_version    = 3
    devai_oauth_live_route_enabled    = true
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    m20_revoke_retry_schedule_active  = true
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live/invocations"
    error_message = "The OAuth integration URI must be exactly ...function:dev-platform-oauth:live/invocations."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_oauth_live) == 1 && aws_lambda_permission.devai_oauth_live[0].qualifier == "live" && aws_lambda_permission.devai_oauth_live[0].statement_id == "AllowDevaiOauthApiLive" && aws_lambda_permission.devai_oauth_live[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
    error_message = "The :live permission must be qualifier live, scoped to the same API source as the old permission."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_oauth) == 1 && aws_lambda_permission.devai_oauth[0].qualifier == null
    error_message = "The old unqualified permission must still exist after step 2 (removed only in step 3)."
  }

  assert {
    condition     = aws_scheduler_schedule.m20[0].target[0].arn == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live" && jsonencode(jsondecode(aws_iam_role_policy.m20_scheduler[0].policy).Statement[0].Resource) == jsonencode(["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth", "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live"])
    error_message = "The scheduler must call :live, and its invoke right must cover :live while the old ARN still exists."
  }

  assert {
    condition     = length(aws_lambda_function_event_invoke_config.m20_oauth_live) == 1 && aws_lambda_function_event_invoke_config.m20_oauth_live[0].qualifier == "live" && aws_lambda_function_event_invoke_config.m20_oauth_live[0].maximum_retry_attempts == 0 && aws_lambda_function_event_invoke_config.m20_oauth[0].qualifier == null
    error_message = "The live async config must exist with no retry, and the unqualified config must stay."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_mcp[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource/invocations" && length(aws_lambda_permission.devai_mcp_live) == 0
    error_message = "Switching OAuth must not touch MCP."
  }
}

# Step 3 for OAuth: the old unqualified permission and the scheduler's $LATEST right go; the live ones stay.
run "oauth_legacy_removed_drops_unqualified_permission_only" {
  command = plan
  variables {
    devai_api_domains_enabled             = true
    devai_oauth_route_enabled             = true
    devai_oauth_live_alias_version        = 3
    devai_oauth_live_route_enabled        = true
    devai_oauth_legacy_permission_removed = true
    m20_revoke_retry_enabled              = true
    m20_revoke_retry_schedule_enabled     = true
    m20_revoke_retry_schedule_active      = true
  }

  assert {
    condition     = length(aws_lambda_permission.devai_oauth) == 0 && length(aws_lambda_permission.devai_oauth_live) == 1
    error_message = "Step 3 removes the unqualified OAuth permission and keeps the :live one."
  }

  assert {
    condition     = jsonencode(jsondecode(aws_iam_role_policy.m20_scheduler[0].policy).Statement[0].Resource) == jsonencode(["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live"])
    error_message = "Step 3 removes the scheduler's right to invoke $LATEST, leaving only :live."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live/invocations"
    error_message = "Step 3 keeps the integration on :live."
  }
}

# MCP only: separate switch, the other product unchanged; its old permission is removed in its own step 3.
run "mcp_live_route_switches_only_mcp" {
  command = plan
  variables {
    devai_api_domains_enabled    = true
    devai_oauth_route_enabled    = true
    devai_mcp_domains_enabled    = true
    devai_mcp_route_enabled      = true
    devai_mcp_live_alias_version = 5
    devai_mcp_live_route_enabled = true
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_mcp[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource:live/invocations" && length(aws_lambda_permission.devai_mcp_live) == 1 && aws_lambda_permission.devai_mcp_live[0].qualifier == "live"
    error_message = "MCP integration must call :live with a :live permission scoped to /mcp."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_mcp) == 1 && aws_lambda_permission.devai_mcp[0].qualifier == null
    error_message = "MCP old permission stays until its own step 3."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_oauth[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth/invocations" && length(aws_lambda_permission.devai_oauth_live) == 0 && length(aws_lambda_alias.devai_oauth_live) == 0
    error_message = "MCP switch must not change the OAuth path."
  }
}

run "mcp_legacy_removed_after_live" {
  command = plan
  variables {
    devai_api_domains_enabled           = true
    devai_mcp_domains_enabled           = true
    devai_mcp_route_enabled             = true
    devai_mcp_live_alias_version        = 5
    devai_mcp_live_route_enabled        = true
    devai_mcp_legacy_permission_removed = true
  }

  assert {
    condition     = length(aws_lambda_permission.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp_live) == 1
    error_message = "MCP step 3 removes only the unqualified permission."
  }
}

# Refusals. Each must fail validation.
run "live_route_without_alias_refused" {
  command = plan
  variables {
    devai_api_domains_enabled      = true
    devai_oauth_route_enabled      = true
    devai_oauth_live_route_enabled = true
  }
  expect_failures = [var.devai_oauth_live_route_enabled]
}

run "live_route_without_api_domain_refused" {
  command = plan
  variables {
    devai_oauth_live_alias_version = 3
    devai_oauth_live_route_enabled = true
    devai_oauth_route_enabled      = true
  }
  expect_failures = [var.devai_oauth_live_route_enabled]
}

run "legacy_removed_without_live_refused" {
  command = plan
  variables {
    devai_api_domains_enabled             = true
    devai_oauth_route_enabled             = true
    devai_oauth_live_alias_version        = 3
    devai_oauth_legacy_permission_removed = true
  }
  expect_failures = [var.devai_oauth_legacy_permission_removed]
}

run "mcp_live_route_without_alias_refused" {
  command = plan
  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_route_enabled      = true
    devai_mcp_live_route_enabled = true
  }
  expect_failures = [var.devai_mcp_live_route_enabled]
}

run "mcp_legacy_removed_without_live_refused" {
  command = plan
  variables {
    devai_mcp_domains_enabled           = true
    devai_mcp_route_enabled             = true
    devai_mcp_live_alias_version        = 5
    devai_mcp_legacy_permission_removed = true
  }
  expect_failures = [var.devai_mcp_legacy_permission_removed]
}

run "alias_version_zero_refused" {
  command = plan
  variables {
    devai_oauth_live_alias_version = 0
  }
  expect_failures = [var.devai_oauth_live_alias_version]
}

run "alias_version_fraction_refused" {
  command = plan
  variables {
    devai_mcp_live_alias_version = 1.5
  }
  expect_failures = [var.devai_mcp_live_alias_version]
}
