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

# RPL-523 DevAI public entry points (devai-api-domains.tf). Mock provider only: no AWS calls, no apply against AWS.
# Off must create nothing. On must scope every Lambda permission to the new HTTP API and create only the routes whose input is set.

run "devai_off_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_acm_certificate.devai_api) == 0 && length(aws_apigatewayv2_api.devai) == 0 && length(aws_apigatewayv2_stage.devai_default) == 0
    error_message = "devai_api_domains_enabled defaults to false: no certificate, HTTP API or stage may be planned."
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_beta) == 0 && length(aws_apigatewayv2_route.devai_beta) == 0 && length(aws_lambda_permission.devai_beta) == 0 && length(aws_apigatewayv2_integration.devai_gateway_auth) == 0 && length(aws_apigatewayv2_route.devai_gateway_auth) == 0 && length(aws_apigatewayv2_integration.devai_oauth) == 0 && length(aws_apigatewayv2_route.devai_oauth) == 0 && length(aws_lambda_permission.devai_oauth) == 0
    error_message = "Off: no integration, route or Lambda permission for the DevAI entry points."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_api) == 0 && length(aws_apigatewayv2_domain_name.devai_oauth) == 0 && length(aws_apigatewayv2_api_mapping.devai_api) == 0 && length(aws_apigatewayv2_api_mapping.devai_oauth) == 0
    error_message = "Off: no custom domain name and no API mapping."
  }

  assert {
    condition     = length(aws_apigatewayv2_api.devai_oauth) == 0 && length(aws_apigatewayv2_stage.devai_oauth_default) == 0
    error_message = "Off: no OAuth HTTP API and no OAuth stage."
  }

  assert {
    condition     = output.devai_api_domain_validation_records == null && output.devai_api_domain_targets == null
    error_message = "Off: outputs are null."
  }
}

run "devai_on_without_routes_or_issued_cert_creates_api_and_certificate_only" {
  command = plan

  variables {
    devai_api_domains_enabled = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_api) == 1 && length(aws_apigatewayv2_api.devai) == 1 && length(aws_apigatewayv2_stage.devai_default) == 1
    error_message = "Enabled: one certificate, one new HTTP API and one $default stage."
  }

  assert {
    condition     = aws_apigatewayv2_api.devai[0].protocol_type == "HTTP" && aws_apigatewayv2_api.devai[0].disable_execute_api_endpoint == true && aws_apigatewayv2_stage.devai_default[0].name == "$default"
    error_message = "The API must be a new HTTP API with the default execute-api endpoint disabled."
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_beta) == 0 && length(aws_apigatewayv2_integration.devai_gateway_auth) == 0 && length(aws_apigatewayv2_integration.devai_oauth) == 0 && length(aws_lambda_permission.devai_beta) == 0 && length(aws_lambda_permission.devai_oauth) == 0
    error_message = "Empty route inputs: no integration and no permission (count 0 per route)."
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_api) == 0 && length(aws_apigatewayv2_api_mapping.devai_api) == 0
    error_message = "Certificate not issued yet: no custom domain name or API mapping (they fail on a pending certificate)."
  }

  assert {
    condition     = length(aws_apigatewayv2_api.devai_oauth) == 1 && length(aws_apigatewayv2_stage.devai_oauth_default) == 1 && length(aws_apigatewayv2_route.devai_oauth) == 0
    error_message = "OAuth has its own HTTP API and stage (one API per host), even with no OAuth route yet."
  }
}

run "devai_routes_match_their_inputs" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
    devai_gateway_origin_host = "gateway-origin.example.com"
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta) == 3 && length(aws_apigatewayv2_route.devai_gateway_auth) == 1 && length(aws_apigatewayv2_route.devai_oauth) == 1 && length(aws_lambda_permission.devai_beta) == 3 && length(aws_lambda_permission.devai_oauth) == 1
    error_message = "Each input set: one route per entry point, one permission per Lambda integration."
  }

  assert {
    condition     = aws_apigatewayv2_route.devai_beta["apply"].route_key == "POST /beta/apply" && aws_apigatewayv2_route.devai_gateway_auth[0].route_key == "ANY /api/v1/auth/{proxy+}" && aws_apigatewayv2_route.devai_oauth[0].route_key == "$default"
    error_message = "Route keys: /beta/apply, /api/v1/auth/{proxy+} (Gateway only, not the whole Gateway) and $default (OAuth)."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_gateway_auth[0].integration_type == "HTTP_PROXY" && aws_apigatewayv2_integration.devai_gateway_auth[0].integration_uri == "https://gateway-origin.example.com/api/v1/auth/{proxy}"
    error_message = "Gateway auth integration is HTTP_PROXY to the Tunnel host, path /api/v1/auth/{proxy}."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_beta["apply"].integration_type == "AWS_PROXY" && aws_apigatewayv2_integration.devai_oauth[0].integration_type == "AWS_PROXY" && aws_apigatewayv2_integration.devai_beta["apply"].payload_format_version == "2.0"
    error_message = "Lambda integrations are AWS_PROXY with payload format 2.0."
  }

  assert {
    condition     = aws_lambda_permission.devai_beta["apply"].function_name == var.devai_beta_function_arns["apply"] && aws_lambda_permission.devai_beta["apply"].principal == "apigateway.amazonaws.com" && aws_lambda_permission.devai_oauth[0].principal == "apigateway.amazonaws.com"
    error_message = "Permissions name only the configured function ARN and the API Gateway principal."
  }
}

run "devai_default_stage_throttling_and_route_scope" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_oauth_function_arn = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
  }

  # source_arn is unknown at plan time with the mock provider, so its value is checked by code review (README), not here.
  assert {
    condition     = aws_apigatewayv2_stage.devai_default[0].default_route_settings[0].throttling_burst_limit == 20 && aws_apigatewayv2_stage.devai_default[0].default_route_settings[0].throttling_rate_limit == 10
    error_message = "Default stage throttling: burst 20, rate 10 req/s unless overridden."
  }

  assert {
    condition     = aws_apigatewayv2_stage.devai_oauth_default[0].default_route_settings[0].throttling_burst_limit == 20 && aws_apigatewayv2_stage.devai_oauth_default[0].default_route_settings[0].throttling_rate_limit == 10
    error_message = "OAuth API stage has the same throttling as the api host's stage."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_operator_owner) == 0
    error_message = "No operator permission without both the operator ARN and the Owner principal."
  }
}

run "operator_gets_no_route_and_owner_invoke_only_as_iam_principal" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_operator_function_arn = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
    devai_owner_principal_arn   = "arn:aws:iam::111122223333:role/owner-example"
  }

  assert {
    condition     = aws_apigatewayv2_route.devai_beta["apply"].route_key == "POST /beta/apply" && aws_apigatewayv2_integration.devai_beta["apply"].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply/invocations"
    error_message = "The /beta/apply route targets only the apply function; the operator is not in any route."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_operator_owner) == 1 && aws_lambda_permission.devai_operator_owner[0].action == "lambda:InvokeFunction" && aws_lambda_permission.devai_operator_owner[0].principal == "arn:aws:iam::111122223333:role/owner-example"
    error_message = "Owner principal gets lambda:InvokeFunction on the operator, as an IAM principal only (no API, no Function URL)."
  }

  assert {
    condition     = length(aws_lambda_permission.devai_beta) == 3 && aws_lambda_permission.devai_beta["apply"].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
    error_message = "No permission is created on the operator through the beta route."
  }
}

run "beta_route_rejects_the_operator_function" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_operator_function_arn = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
  }

  # INF85-M01: the beta exact-name allow-list refuses the operator (precondition on the integration).
  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "devai_domains_and_mappings_after_issued_certificate" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_certificate_issued  = true
  }

  assert {
    condition     = length(aws_apigatewayv2_domain_name.devai_api) == 1 && length(aws_apigatewayv2_domain_name.devai_oauth) == 1 && length(aws_apigatewayv2_api_mapping.devai_api) == 1 && length(aws_apigatewayv2_api_mapping.devai_oauth) == 1
    error_message = "Issued certificate: two regional domain names and two API mappings."
  }

  assert {
    condition     = aws_apigatewayv2_domain_name.devai_api[0].domain_name == "api.devai.ranikunlabs.com" && aws_apigatewayv2_domain_name.devai_oauth[0].domain_name == "oauth.devai.ranikunlabs.com" && aws_apigatewayv2_domain_name.devai_api[0].domain_name_configuration[0].endpoint_type == "REGIONAL"
    error_message = "Domain names are the two DevAI hosts, REGIONAL endpoints."
  }
}

run "api_host_has_no_default_route_and_oauth_api_has_only_default" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
    devai_gateway_origin_host = "gateway-origin.example.com"
  }

  # The api host's API carries only the per-function /beta/* routes and /api/v1/auth/{proxy+}. No $default, so unmatched paths get API Gateway's 404.
  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta) == 3 && length(aws_apigatewayv2_route.devai_gateway_auth) == 1 && aws_apigatewayv2_route.devai_beta["apply"].route_key != "$default" && aws_apigatewayv2_route.devai_gateway_auth[0].route_key != "$default"
    error_message = "api.devai API: only the beta and Gateway auth routes, neither is $default."
  }

  # The OAuth API has exactly one route, and it is $default.
  assert {
    condition     = length(aws_apigatewayv2_route.devai_oauth) == 1 && aws_apigatewayv2_route.devai_oauth[0].route_key == "$default" && length(aws_apigatewayv2_api.devai_oauth) == 1
    error_message = "OAuth API: exactly one route, $default, on its own API."
  }

  # OAuth permission is scoped to the OAuth API only. Its source_arn is built from aws_apigatewayv2_api.devai_oauth[0]; the value is not
  # known at plan time with the mock provider, so this is checked by code review (README), not by an assertion here.
  assert {
    condition     = length(aws_lambda_permission.devai_oauth) == 1 && aws_lambda_permission.devai_oauth[0].principal == "apigateway.amazonaws.com"
    error_message = "OAuth Lambda permission exists once, for the API Gateway principal."
  }
}

# RPL-523 INF85-M01: the operator function is refused by NAME, so an empty devai_operator_function_arn cannot bypass it.
# Both public Lambda routes allow-list the approved names (beta: apply, invite-accept; oauth: <env>-platform-oauth).

run "beta_empty_operator_input_still_rejects_operator_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    # devai_operator_function_arn deliberately left empty.
  }

  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "beta_rejects_name_outside_allow_list" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-some-other-fn"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "beta_refuses_signup_link_key_until_its_route_is_decided" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
      signup_link   = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-signup-link"
    }
  }

  expect_failures = [var.devai_beta_function_arns]
}

run "oauth_empty_operator_input_still_rejects_operator_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
    # devai_operator_function_arn deliberately left empty.
  }

  expect_failures = [aws_apigatewayv2_integration.devai_oauth]
}

run "oauth_rejects_beta_function_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_oauth]
}

# RPL-523 #85 Delta (152912d) 85-01 / INF85-M01: exact-name allow-list, no regex. Each bypass below must be refused.

run "beta_rejects_suffix_bypass_of_an_approved_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply-x"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "beta_rejects_other_prefix_with_an_approved_suffix" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:evil-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "beta_accepts_exact_invite_accept_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta) == 3
    error_message = "The exact invite-accept name must pass the allow-list."
  }
}

run "oauth_rejects_other_prefix_with_oauth_suffix" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-other-oauth"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_oauth]
}

run "oauth_rejects_suffix_bypass_of_the_approved_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth-x"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_oauth]
}

# RPL-523: 3 exact POST routes onto 2 functions (oh-my-ai #475 http-handlers.mjs). signup-link has no route.
run "beta_both_gives_three_routes_two_integrations_three_permissions" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_beta) == 2 && length(aws_apigatewayv2_route.devai_beta) == 3 && length(aws_lambda_permission.devai_beta) == 3
    error_message = "Both functions: 2 integrations, 3 routes, 3 permissions."
  }

  assert {
    condition     = aws_apigatewayv2_route.devai_beta["apply"].route_key == "POST /beta/apply" && aws_apigatewayv2_route.devai_beta["invite"].route_key == "POST /beta/invite" && aws_apigatewayv2_route.devai_beta["invite_accept"].route_key == "POST /beta/invite/accept"
    error_message = "Exact POST route keys, no ANY and no {proxy+}."
  }

  assert {
    condition     = aws_apigatewayv2_integration.devai_beta["invite_accept"].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept/invocations"
    error_message = "invite and invite/accept both integrate the invite-accept function."
  }

  assert {
    condition     = aws_lambda_permission.devai_beta["apply"].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply" && aws_lambda_permission.devai_beta["invite"].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept" && aws_lambda_permission.devai_beta["invite_accept"].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    error_message = "Each permission names the function behind its own route."
  }

  assert {
    condition     = length(toset([for p in aws_lambda_permission.devai_beta : p.statement_id])) == 3
    error_message = "Statement ids are distinct per route."
  }
}

# source_arn ("${execution_arn}/*/POST/beta/<exact path>") embeds the API execution ARN, unknown at plan time with the mock provider
# (override and apply of the whole root were both tried and do not work here), so it is checked by code review (README), not asserted.

run "beta_partial_map_is_refused" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
    }
  }

  expect_failures = [var.devai_beta_function_arns]
}

run "beta_map_with_empty_value_is_refused" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = ""
    }
  }

  expect_failures = [var.devai_beta_function_arns]
}

run "beta_rejects_mismatched_arn_for_key" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-signup-link"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  expect_failures = [aws_apigatewayv2_integration.devai_beta]
}

run "beta_rejects_unknown_key" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
      operator      = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
    }
  }

  expect_failures = [var.devai_beta_function_arns]
}

run "beta_off_with_arns_set_creates_nothing" {
  command = plan

  variables {
    devai_api_domains_enabled = false
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.devai_beta) == 0 && length(aws_apigatewayv2_route.devai_beta) == 0 && length(aws_lambda_permission.devai_beta) == 0
    error_message = "Master switch off: no beta resources even with ARNs set."
  }
}

run "oauth_rejects_old_pilot_function_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-remote-harness-pilot-oauth"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_oauth]
}

run "oauth_accepts_dev_platform_oauth_only" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_oauth) == 1
    error_message = "The DEV OAuth function name (<env>-platform-oauth) must pass the allow-list."
  }
}

# RPL-523 plan B: no API-wide CORS (Core #98 per-path CORS passes through); exact OPTIONS routes for the beta paths only.
run "beta_options_routes_exact_and_api_has_no_cors" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_beta_function_arns = {
      apply         = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-apply"
      invite_accept = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-invite-accept"
    }
    devai_gateway_origin_host = "gw.example.com"
    devai_oauth_function_arn  = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta) + length(aws_apigatewayv2_route.devai_beta_options) == 6 && length(aws_apigatewayv2_integration.devai_beta) == 2 && length(aws_lambda_permission.devai_beta) + length(aws_lambda_permission.devai_beta_options) == 6
    error_message = "Both ARNs: 6 routes (3 POST + 3 OPTIONS), 2 integrations, 6 permissions."
  }

  assert {
    condition = (
      aws_apigatewayv2_route.devai_beta_options["apply"].route_key == "OPTIONS /beta/apply" &&
      aws_apigatewayv2_route.devai_beta_options["invite"].route_key == "OPTIONS /beta/invite" &&
      aws_apigatewayv2_route.devai_beta_options["invite_accept"].route_key == "OPTIONS /beta/invite/accept"
    )
    error_message = "OPTIONS route keys must be the exact three beta paths."
  }

  assert {
    condition     = alltrue([for r in aws_apigatewayv2_route.devai_beta_options : startswith(r.route_key, "OPTIONS /beta/") && r.authorizer_id == null]) && alltrue([for r in aws_apigatewayv2_route.devai_beta : r.authorizer_id == null])
    error_message = "Beta routes (POST and OPTIONS) must have no authorizer, and OPTIONS exists only under /beta/."
  }

  assert {
    condition = (
      aws_lambda_permission.devai_beta_options["apply"].function_name == var.devai_beta_function_arns["apply"] &&
      aws_lambda_permission.devai_beta_options["invite"].function_name == var.devai_beta_function_arns["invite_accept"] &&
      aws_lambda_permission.devai_beta_options["invite_accept"].function_name == var.devai_beta_function_arns["invite_accept"] &&
      length(toset([for p in concat(values(aws_lambda_permission.devai_beta), values(aws_lambda_permission.devai_beta_options)) : p.statement_id])) == 6
    )
    error_message = "OPTIONS permissions must target the same function as the POST route, with unique statement ids."
  }

  assert {
    condition     = length(aws_apigatewayv2_api.devai[0].cors_configuration) == 0 && length(aws_apigatewayv2_api.devai_oauth[0].cors_configuration) == 0
    error_message = "No API may carry cors_configuration (Core #98 per-path CORS must pass through)."
  }
}

run "beta_options_off_when_no_beta_arns" {
  command = plan

  variables {
    devai_api_domains_enabled = true
  }

  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta_options) == 0 && length(aws_lambda_permission.devai_beta_options) == 0
    error_message = "No beta ARNs: no OPTIONS routes or permissions."
  }
}

run "disabled_creates_no_options_routes" {
  command = plan

  assert {
    condition     = length(aws_apigatewayv2_route.devai_beta_options) == 0 && length(aws_lambda_permission.devai_beta_options) == 0
    error_message = "Master switch off: nothing."
  }
}

# MCP host (RPL-523): off by default, own API/certificate, permission scoped to the MCP API, existing api/oauth unchanged.

run "mcp_off_by_default_creates_nothing" {
  command = plan

  variables {
    devai_api_domains_enabled = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 0 && length(aws_apigatewayv2_api.devai_mcp) == 0 && length(aws_apigatewayv2_stage.devai_mcp_default) == 0 && length(aws_apigatewayv2_integration.devai_mcp) == 0 && length(aws_apigatewayv2_route.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp) == 0 && length(aws_apigatewayv2_domain_name.devai_mcp) == 0 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 0
    error_message = "devai_mcp_function_arn empty: no MCP resource may be planned."
  }

  assert {
    condition     = length(aws_acm_certificate.devai_api) == 1 && aws_acm_certificate.devai_api[0].domain_name == "api.devai.ranikunlabs.com" && toset(aws_acm_certificate.devai_api[0].subject_alternative_names) == toset(["oauth.devai.ranikunlabs.com"])
    error_message = "The existing api/oauth certificate must keep its names (no mcp SAN)."
  }
}

run "mcp_master_switch_off_creates_nothing" {
  command = plan

  variables {
    devai_mcp_function_arn       = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
    devai_mcp_certificate_issued = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 0 && length(aws_apigatewayv2_api.devai_mcp) == 0 && length(aws_lambda_permission.devai_mcp) == 0 && length(aws_apigatewayv2_domain_name.devai_mcp) == 0
    error_message = "devai_api_domains_enabled = false: no MCP resource may be planned."
  }
}

run "mcp_on_creates_own_api_certificate_and_scoped_permission" {
  command = plan

  variables {
    devai_api_domains_enabled    = true
    devai_certificate_issued     = true
    devai_oauth_function_arn     = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
    devai_mcp_function_arn       = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
    devai_mcp_certificate_issued = true
  }

  assert {
    condition     = length(aws_acm_certificate.devai_mcp) == 1 && aws_acm_certificate.devai_mcp[0].domain_name == "mcp.devai.ranikunlabs.com" && length(aws_acm_certificate.devai_api) == 1 && toset(aws_acm_certificate.devai_api[0].subject_alternative_names) == toset(["oauth.devai.ranikunlabs.com"])
    error_message = "MCP must use its own certificate; the api/oauth certificate keeps its names."
  }

  assert {
    condition     = aws_apigatewayv2_api.devai_mcp[0].name == "test-dev-devai-mcp-domains" && aws_apigatewayv2_api.devai_mcp[0].disable_execute_api_endpoint && aws_apigatewayv2_route.devai_mcp[0].route_key == "$default" && aws_apigatewayv2_integration.devai_mcp[0].integration_type == "AWS_PROXY"
    error_message = "MCP API: own HTTP API, execute-api endpoint disabled, $default AWS_PROXY route."
  }

  assert {
    condition     = aws_lambda_permission.devai_mcp[0].statement_id == "AllowDevaiMcpApi" && aws_lambda_permission.devai_mcp[0].principal == "apigateway.amazonaws.com" && aws_lambda_permission.devai_mcp[0].function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
    error_message = "MCP permission must target only the MCP function via API Gateway."
  }

  assert {
    condition     = aws_apigatewayv2_domain_name.devai_mcp[0].domain_name == "mcp.devai.ranikunlabs.com" && length(aws_apigatewayv2_api_mapping.devai_mcp) == 1
    error_message = "MCP domain name and mapping after the MCP certificate is issued."
  }

  assert {
    condition     = aws_apigatewayv2_domain_name.devai_api[0].domain_name == "api.devai.ranikunlabs.com" && aws_apigatewayv2_domain_name.devai_oauth[0].domain_name == "oauth.devai.ranikunlabs.com" && length(aws_apigatewayv2_route.devai_oauth) == 1 && aws_lambda_permission.devai_oauth[0].statement_id == "AllowDevaiOauthApi"
    error_message = "Existing api/oauth domains, route and permission must be unchanged."
  }
}

run "mcp_domain_waits_for_its_certificate" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource"
  }

  assert {
    condition     = length(aws_apigatewayv2_api.devai_mcp) == 1 && length(aws_apigatewayv2_domain_name.devai_mcp) == 0 && length(aws_apigatewayv2_api_mapping.devai_mcp) == 0
    error_message = "MCP domain name and mapping only after devai_mcp_certificate_issued = true."
  }
}

run "mcp_rejects_other_function_name" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_mcp]
}

run "mcp_rejects_operator_function" {
  command = plan

  variables {
    devai_api_domains_enabled = true
    devai_mcp_function_arn    = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-devai-beta-operator"
  }

  expect_failures = [aws_apigatewayv2_integration.devai_mcp]
}

run "mcp_rejects_malformed_arn" {
  command = plan

  variables {
    devai_mcp_function_arn = "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource:live"
  }

  expect_failures = [var.devai_mcp_function_arn]
}

run "mcp_rejects_bad_hostname" {
  command = plan

  variables {
    devai_mcp_domain_name = "https://MCP.devai.ranikunlabs.com/"
  }

  expect_failures = [var.devai_mcp_domain_name]
}
