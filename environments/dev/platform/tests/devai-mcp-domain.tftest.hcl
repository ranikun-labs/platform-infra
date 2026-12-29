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

# RPL-521 MCP public entry point (devai-mcp-domain.tf). Mock provider only: no AWS calls, no apply against AWS.
# Off must create nothing. On must create the certificate, API and stage; the route, integration and permission only with
# the approved function ARN; the domain name and mapping only after the certificate is issued. The DevAI certificate stays
# unchanged (no SAN added).

run "mcp_off_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 0 && length(aws_apigatewayv2_api.devai_mcp) == 0 && length(aws_apigatewayv2_stage.devai_mcp_default) == 0
    error_message = "devai_mcp_domains_enabled defaults to false: no MCP certificate, HTTP API or stage may be planned."
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_mcp) == 0 && length(aws_apigatewayv2_route.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp) == 0
    error_message = "Off: no MCP integration, route or Lambda permission."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_mcp) == 0 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 0
    error_message = "Off: no MCP custom domain name and no API mapping."
  }

  assert {
    condition     = output.devai_mcp_domain_validation_records == null && output.devai_mcp_domain_target == null
    error_message = "Off: MCP outputs are null."
  }
}

run "mcp_on_without_function_creates_api_and_certificate_only" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 1 && length(aws_apigatewayv2_api.devai_mcp) == 1 && length(aws_apigatewayv2_stage.devai_mcp_default) == 1
    error_message = "Enabled: one MCP certificate, one MCP HTTP API and one $default stage."
  }

  assert {
    condition     = aws_apigatewayv2_api.devai_mcp[0].protocol_type == "HTTP" && aws_apigatewayv2_api.devai_mcp[0].disable_execute_api_endpoint == true && aws_apigatewayv2_stage.devai_mcp_default[0].name == "$default"
    error_message = "The MCP API must be a new HTTP API with the default execute-api endpoint disabled."
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_mcp) == 0 && length(aws_apigatewayv2_route.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp) == 0
    error_message = "No function ARN: no integration, route or permission (count 0)."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_mcp) == 0 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 0
    error_message = "Certificate not issued yet: no MCP domain name or API mapping."
  }
}

run "mcp_certificate_separate_and_devai_certificate_unchanged" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_mcp_domains_enabled = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 1 && aws_acm_certificate.devai_mcp[0].domain_name == "mcp.devai.ranikunlabs.com"
    error_message = "MCP certificate: its own certificate for mcp.devai.ranikunlabs.com."
  }

  assert {
    condition     = aws_acm_certificate.devai_api[0].domain_name == "api.devai.ranikunlabs.com" && contains(aws_acm_certificate.devai_api[0].subject_alternative_names, "oauth.devai.ranikunlabs.com") && !contains(aws_acm_certificate.devai_api[0].subject_alternative_names, "mcp.devai.ranikunlabs.com")
    error_message = "DevAI certificate must not change: its SAN keeps oauth and never gets mcp."
  }
}

run "mcp_route_matches_approved_function" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_mcp) == 1 && length(aws_apigatewayv2_route.devai_mcp) == 1 && length(aws_lambda_permission.devai_mcp) == 1
    error_message = "Approved function ARN: one integration, one route, one permission."
  }

  assert {
    condition     = aws_apigatewayv2_route.devai_mcp[0].route_key == "ANY /mcp" && aws_apigatewayv2_integration.devai_mcp[0].integration_type == "AWS_PROXY" && aws_apigatewayv2_integration.devai_mcp[0].payload_format_version == "2.0" && aws_apigatewayv2_integration.devai_mcp[0].timeout_milliseconds == 29000
    error_message = "MCP route is ANY /mcp, AWS_PROXY, payload 2.0, timeout 29000 ms."
  }

  assert {
    condition     = aws_lambda_permission.devai_mcp[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource" && aws_lambda_permission.devai_mcp[0].principal == "apigateway.amazonaws.com"
    error_message = "Permission names only the MCP function and the API Gateway principal."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_mcp) == 0 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 0
    error_message = "Route on, certificate still not issued: no domain name or mapping yet (2nd step)."
  }
}

run "mcp_domain_and_mapping_after_issued_certificate" {
  command = plan

  variables {
    devai_mcp_domains_enabled    = true
    devai_mcp_certificate_issued = true
    devai_mcp_function_arn       = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_mcp) == 1 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 1
    error_message = "Certificate issued: one MCP domain name and one API mapping."
  }

  assert {
    condition     = aws_apigatewayv2_domain_name.devai_mcp[0].domain_name_configuration[0].endpoint_type == "REGIONAL" && aws_apigatewayv2_domain_name.devai_mcp[0].domain_name_configuration[0].security_policy == "TLS_1_2"
    error_message = "MCP domain name is REGIONAL with TLS_1_2."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_oauth) == 0 && length(aws_apigatewayv2_domain_name.devai_api) == 0
    error_message = "Enabling MCP must not plan any DevAI api or oauth domain name."
  }
}

run "mcp_rejects_function_name_outside_approved_name" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource-x"
  }

  expect_failures = [
    aws_apigatewayv2_integration.devai_mcp[0],
  ]
}

run "mcp_rejects_operator_function_name" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
  }

  expect_failures = [
    aws_apigatewayv2_integration.devai_mcp[0],
  ]
}

run "mcp_rejects_oauth_function_name" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
  }

  expect_failures = [
    aws_apigatewayv2_integration.devai_mcp[0],
  ]
}

run "mcp_rejects_non_lambda_arn" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource:1"
  }

  expect_failures = [
    var.devai_mcp_function_arn,
  ]
}

run "mcp_rejects_host_equal_to_devai_api_host" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_domain_name     = "api.devai.ranikunlabs.com"
  }

  expect_failures = [
    aws_acm_certificate.devai_mcp[0],
  ]
}

# RPL-521: the route switch builds the approved MCP ARN from aws_region and aws_account_id (no ARN in the repo).
run "mcp_route_switch_builds_approved_arn" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_route_enabled   = true
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_mcp) == 1 && length(aws_apigatewayv2_route.devai_mcp) == 1 && length(aws_lambda_permission.devai_mcp) == 1
    error_message = "Switch on: one MCP integration, one ANY /mcp route, one Lambda permission."
  }

  assert {
    condition     = aws_lambda_permission.devai_mcp[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource" && aws_apigatewayv2_route.devai_mcp[0].route_key == "ANY /mcp"
    error_message = "Switch on: the permission names the approved <env>-platform-mcp-resource ARN built from aws_region and aws_account_id."
  }
}

run "mcp_verify_route_off_creates_nothing" {
  command = plan

  variables {
    devai_mcp_domains_enabled = true
    devai_mcp_route_enabled   = true
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_mcp_verify) == 0 && length(aws_lambda_permission.devai_mcp_verify) == 0 && length(aws_lambda_permission.devai_mcp_verify_live) == 0
    error_message = "Verify switch off (default): no verification route and no verification permission."
  }
}

run "mcp_verify_route_on_adds_exactly_one_path_and_permission" {
  command = plan

  variables {
    devai_mcp_domains_enabled      = true
    devai_mcp_route_enabled        = true
    devai_mcp_verify_route_enabled = true
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_mcp_verify) == 1 && length(aws_lambda_permission.devai_mcp_verify) == 1 && length(aws_lambda_permission.devai_mcp_verify_live) == 0
    error_message = "Verify switch on (live route off): one GET route and one unqualified permission (2 adds). No live permission."
  }

  assert {
    condition     = aws_apigatewayv2_route.devai_mcp_verify[0].route_key == "GET /.well-known/openai-apps-challenge" && length(aws_apigatewayv2_route.devai_mcp) == 1 && aws_apigatewayv2_route.devai_mcp[0].route_key == "ANY /mcp"
    error_message = "The verify route is the exact GET path only; the ANY /mcp route is unchanged."
  }

  assert {
    condition     = strcontains(file("devai-mcp-verify-route.tf"), "\"$${aws_apigatewayv2_api.devai_mcp[0].execution_arn}/*/GET$${local.devai_mcp_verify_path}\"") && aws_lambda_permission.devai_mcp_verify[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
    error_message = "The verify permission allows only this GET path on the approved MCP function (source ARN from the single local)."
  }
}

# Verify path + live route on: the unqualified permission and the :live permission each appear once (1 and 1).
run "mcp_verify_with_live_adds_one_permission_each" {
  command = plan
  variables {
    devai_api_domains_enabled      = true
    devai_oauth_route_enabled      = true
    devai_mcp_domains_enabled      = true
    devai_mcp_route_enabled        = true
    devai_mcp_live_alias_version   = 5
    devai_mcp_live_route_enabled   = true
    devai_mcp_verify_route_enabled = true
  }

  assert {
    condition     = length(aws_lambda_permission.devai_mcp_verify) == 1 && length(aws_lambda_permission.devai_mcp_verify_live) == 1
    error_message = "Verify on with live on: one unqualified verify permission and one :live verify permission (1 and 1)."
  }

  assert {
    condition     = aws_lambda_permission.devai_mcp_verify_live[0].qualifier == "live" && aws_lambda_permission.devai_mcp_verify_live[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource" && aws_apigatewayv2_integration.devai_mcp[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource:live/invocations"
    error_message = "The verify :live permission must have qualifier live on the approved MCP function; the integration calls :live."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_mcp) == 1 && length(aws_lambda_permission.devai_mcp_live) == 1 && length(aws_apigatewayv2_route.devai_mcp_verify) == 1
    error_message = "Verify on does not remove the existing MCP permissions; the old unqualified one stays until its own step 3."
  }
}

# Legacy unqualified permission removed after live: verify keeps only the :live permission (0 and 1).
run "mcp_verify_legacy_removed_after_live" {
  command = plan
  variables {
    devai_api_domains_enabled           = true
    devai_mcp_domains_enabled           = true
    devai_mcp_route_enabled             = true
    devai_mcp_live_alias_version        = 5
    devai_mcp_live_route_enabled        = true
    devai_mcp_legacy_permission_removed = true
    devai_mcp_verify_route_enabled      = true
  }

  assert {
    condition     = length(aws_lambda_permission.devai_mcp_verify) == 0 && length(aws_lambda_permission.devai_mcp_verify_live) == 1 && length(aws_lambda_permission.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp_live) == 1
    error_message = "After step 3: verify unqualified permission removed (0), verify :live kept (1); MCP keeps only the :live permission."
  }
}

# Verify path enabled without the MCP route must be refused by validation.
run "mcp_verify_without_mcp_route_refused" {
  command = plan
  variables {
    devai_mcp_domains_enabled      = true
    devai_mcp_route_enabled        = false
    devai_mcp_verify_route_enabled = true
  }
  expect_failures = [var.devai_mcp_verify_route_enabled]
}
