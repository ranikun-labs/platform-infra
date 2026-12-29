# RPL-633: the document hub account check, its alias and its one environment key. Mock provider, no AWS call.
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
  aws_region                        = "ap-northeast-2"
  aws_account_id                    = "111122223333"
  identity_lambda_enabled           = true
  identity_table_name               = "reused-identity-table"
  lambda_filename                   = "x.zip"
  lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  lambda_reserved_concurrency       = 10
  account_status_clock_skew_seconds = 30
  api_id                            = "abc123"
  disconnect_enabled                = true
  dev_ai_email_login_enabled        = true
  dev_ai_email_signup_enabled       = false
  dev_ai_auth = {
    enabled                 = true
    environment             = "dev"
    issuer                  = "urn:test:issuer"
    audience                = "test-aud"
    email_key_id            = "k1"
    sender                  = "dev"
    allowed_origins         = ["https://fe.example.test"]
    pending_window_seconds  = 900
    code_ttl_seconds        = 600
    max_attempts            = 5
    resend_cooldown_seconds = 1
    consent_confirm_enabled = true
    fe_origin               = "https://fe.example.test"
    consent_clients         = [{ client_id = "test-client", name = "Test Client", scopes_cap = "mcp:read" }]
  }
}

run "off_by_default" {
  command = apply

  assert {
    condition     = length(aws_lambda_alias.document_hub) == 0 && output.document_hub_alias_arn == null && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED")
    error_message = "The default must add no alias and no environment key."
  }
}

run "switch_alone_creates_nothing" {
  command = plan

  variables {
    identity_lambda_enabled            = false
    document_hub_account_check_enabled = true
  }

  assert {
    condition     = length(aws_lambda_alias.document_hub) + length(aws_lambda_function.identity) == 0
    error_message = "The check switch must create nothing while the Identity Lambda is off."
  }
}

run "on_adds_one_alias_and_one_key" {
  command = apply

  variables {
    document_hub_account_check_enabled = true
  }

  assert {
    condition     = aws_lambda_alias.document_hub[0].name == "document-hub" && aws_lambda_alias.document_hub[0].function_name == "ranikun-platform-dev-identity" && aws_lambda_alias.document_hub[0].function_version == "1"
    error_message = "The alias must be document-hub on a published version."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED == "true"
    error_message = "The app switch must be on."
  }
  assert {
    condition     = aws_lambda_permission.api[0].qualifier == "live" && strcontains(aws_apigatewayv2_integration.identity[0].integration_uri, ":live/") && alltrue([for k in output.route_keys : !strcontains(k, "document-hub")])
    error_message = "The public API must keep using only the live alias."
  }
}

run "needs_dev_ai_auth" {
  command = plan

  variables {
    document_hub_account_check_enabled = true
    disconnect_enabled                 = false
    dev_ai_auth                        = { enabled = false }
  }

  expect_failures = [aws_lambda_function.identity]
}
