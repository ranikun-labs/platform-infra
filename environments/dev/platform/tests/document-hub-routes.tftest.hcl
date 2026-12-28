# RPL-633: document hub web routes. Mock provider, plan only. No AWS call.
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

run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_apigatewayv2_integration.document_hub) + length(aws_apigatewayv2_route.document_hub) + length(aws_lambda_permission.document_hub) == 0
    error_message = "The default must create no document hub route."
  }
}

run "needs_the_devai_api" {
  command = plan

  variables {
    document_hub_web_routes_enabled = true
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.document_hub) + length(aws_apigatewayv2_route.document_hub) + length(aws_lambda_permission.document_hub) + length(aws_apigatewayv2_api.devai) == 0
    error_message = "The route switch must create nothing while the DevAI API is off."
  }
}

run "devai_api_alone_has_no_hub_route" {
  command = plan

  variables {
    devai_api_domains_enabled = true
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.document_hub) + length(aws_apigatewayv2_route.document_hub) + length(aws_lambda_permission.document_hub) == 0
    error_message = "The DevAI API must not open the hub by itself."
  }
}

run "exact_routes_on_the_web_alias" {
  command = plan

  variables {
    devai_api_domains_enabled       = true
    document_hub_web_routes_enabled = true
    document_hub_web_cors_origin    = "https://devai.ranikunlabs.com"
  }

  assert {
    condition = toset([for r in aws_apigatewayv2_route.document_hub : r.route_key]) == toset([
      "GET /api/v1/document-hub/categories",
      "POST /api/v1/document-hub/categories",
      "PATCH /api/v1/document-hub/categories/{categoryId}",
      "DELETE /api/v1/document-hub/categories/{categoryId}",
      "GET /api/v1/document-hub/documents",
      "POST /api/v1/document-hub/documents",
      "GET /api/v1/document-hub/documents/{documentId}",
      "PATCH /api/v1/document-hub/documents/{documentId}",
      "DELETE /api/v1/document-hub/documents/{documentId}",
      "GET /api/v1/document-hub/documents/{documentId}/download",
      "GET /api/v1/document-hub/usage",
      "OPTIONS /api/v1/document-hub/categories",
      "OPTIONS /api/v1/document-hub/categories/{categoryId}",
      "OPTIONS /api/v1/document-hub/documents",
      "OPTIONS /api/v1/document-hub/documents/{documentId}",
      "OPTIONS /api/v1/document-hub/documents/{documentId}/download",
      "OPTIONS /api/v1/document-hub/usage",
    ]) && length(aws_apigatewayv2_route.document_hub) == 17
    error_message = "Exactly the 11 contract routes and one OPTIONS per path."
  }
  assert {
    condition     = aws_apigatewayv2_integration.document_hub[0].integration_uri == "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:web/invocations" && aws_apigatewayv2_integration.document_hub[0].payload_format_version == "1.0"
    error_message = "Every route must reach the web alias with payload 1.0."
  }
  assert {
    condition     = length(aws_lambda_permission.document_hub) == 17 && alltrue([for p in aws_lambda_permission.document_hub : p.qualifier == "web" && p.function_name == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub" && p.principal == "apigateway.amazonaws.com" && p.action == "lambda:InvokeFunction"])
    error_message = "One permission per route, on the web alias only."
  }
  # The API execution ARN is unknown at plan with the mock provider, so the rest of each source ARN is compared here and the
  # source line is checked below.
  assert {
    condition     = keys(aws_lambda_permission.document_hub) == keys(aws_apigatewayv2_route.document_hub) && alltrue([for id, r in aws_apigatewayv2_route.document_hub : local.document_hub_source_suffixes[id] == "/*/${replace(r.route_key, " ", "")}"])
    error_message = "Each source ARN must name its own method and path."
  }
  assert {
    condition     = length(aws_lambda_permission.document_hub) == 17 && strcontains(file("document-hub-routes.tf"), "= \"$${aws_apigatewayv2_api.devai[0].execution_arn}$${local.document_hub_source_suffixes[each.key]}\"")
    error_message = "The source ARN must be the DevAI API plus the exact suffix."
  }
  assert {
    condition     = length(aws_apigatewayv2_api.devai[0].cors_configuration) == 0 && length(aws_apigatewayv2_stage.devai_default[0].route_settings) == 0 && aws_apigatewayv2_stage.devai_default[0].default_route_settings[0].throttling_burst_limit == 20 && aws_apigatewayv2_stage.devai_default[0].default_route_settings[0].throttling_rate_limit == 10
    error_message = "No API-wide CORS, and the hub routes use the same throttling as the other routes."
  }
}
