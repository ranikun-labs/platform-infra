mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/ranikun-platform-dev-identity-exec" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/x-AbCdEf" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { version = "1" }
  }
  mock_resource "aws_lambda_alias" {
    defaults = { invoke_arn = "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-platform-dev-identity:live/invocations" }
  }
}

variables {
  aws_region     = "ap-northeast-2"
  aws_account_id = "111122223333"
}

run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_lambda_function.identity) == 0 && length(aws_iam_role.identity) == 0 && length(aws_secretsmanager_secret.devai_signing) == 0 && length(aws_dynamodb_table.identity) == 0 && length(aws_apigatewayv2_integration.identity) == 0 && length(aws_apigatewayv2_route.identity) == 0
    error_message = "With identity_lambda_enabled = false (default) this root must create nothing."
  }
}

run "enabled_contract" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "platform-core-app-lambda.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    frontend_origins                  = ["https://fe.example.test"]
  }

  assert {
    condition     = aws_lambda_function.identity[0].runtime == "java21" && aws_lambda_function.identity[0].memory_size == 1024 && aws_lambda_function.identity[0].publish == true
    error_message = "Lambda must be java21, 1024 MB, with published versions."
  }
  assert {
    condition     = aws_lambda_function.identity[0].snap_start[0].apply_on == "PublishedVersions"
    error_message = "SnapStart must apply on PublishedVersions."
  }
  assert {
    condition     = length(aws_lambda_function.identity[0].vpc_config) == 0
    error_message = "Non-VPC: no vpc_config."
  }
  assert {
    condition     = aws_lambda_function.identity[0].handler == "com.ranikunlabs.platform.core.lambda.StreamLambdaHandler::handleRequest"
    error_message = "Handler must be the StreamLambdaHandler from platform-services."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_ACCOUNT_STATUS_TABLE == "dev-platform-account-status" && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_ACCOUNT_STATUS_ENDPOINT_OVERRIDE")
    error_message = "Env must name the reused tables and never set the endpoint override."
  }
  assert {
    condition     = aws_lambda_alias.live[0].name == "live" && aws_lambda_permission.api[0].qualifier == "live"
    error_message = "API traffic must target the alias, which SnapStart requires."
  }
  assert {
    condition     = aws_apigatewayv2_integration.identity[0].payload_format_version == "1.0" && length(aws_apigatewayv2_route.identity) == 1
    error_message = "Integration must use payload 1.0 (AwsProxyRequest handler) and routes stay under dev-ai."
  }
  assert {
    condition     = length(aws_dynamodb_table.identity) == 0 && length(aws_iam_role_policy.identity_table) == 0 && length(aws_iam_role_policy.ses) == 0
    error_message = "Identity table and SES grants are off unless explicitly configured."
  }
  assert {
    condition     = length(aws_secretsmanager_secret.devai_signing) == 1 && length(aws_secretsmanager_secret.upstash) == 1
    error_message = "Two secret shells are defined (no values)."
  }
}

run "identity_table_and_ses" {
  # Plan only: prevent_destroy on the table blocks the mock apply teardown.
  command = plan

  variables {
    identity_lambda_enabled           = true
    create_identity_table             = true
    lambda_s3_bucket                  = "artifact-bucket"
    lambda_s3_key                     = "identity/app.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_from_address                  = "no-reply@notify.example.test"
  }

  assert {
    condition     = aws_dynamodb_table.identity[0].deletion_protection_enabled == true && aws_dynamodb_table.identity[0].point_in_time_recovery[0].enabled == true && aws_dynamodb_table.identity[0].ttl[0].enabled == true
    error_message = "Identity table needs deletion protection, PITR and TTL."
  }
  assert {
    condition     = length(aws_iam_role_policy.identity_table) == 1 && length(aws_iam_role_policy.ses) == 1
    error_message = "Table and SES policies are separate inline policies."
  }
}

run "rejects_secret_looking_env" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_JWT_SECRET_KEY = "x" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_routes_outside_dev_ai" {
  command = plan

  variables {
    api_route_keys = ["ANY /api/v1/auth/{proxy+}"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_wildcard_origin" {
  command = plan

  variables {
    frontend_origins = ["https://*.example.test"]
  }
  expect_failures = [var.frontend_origins]
}

run "enabled_without_clock_skew_fails" {
  command = plan

  variables {
    identity_lambda_enabled = true
    lambda_filename         = "x.zip"
    lambda_source_code_hash = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    api_id                  = "abc123"
  }
  expect_failures = [aws_lambda_function.identity]
}
