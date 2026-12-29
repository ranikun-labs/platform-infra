# RPL-673: the email login switch (PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED). Mocked plan, no AWS call.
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
  dev_ai_email_login_enabled        = true
  dev_ai_email_signup_enabled       = false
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


run "email_login_true_sends_true" {
  command = apply
  variables {
    dev_ai_email_login_enabled  = true
    dev_ai_email_signup_enabled = false
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED == "true"
    error_message = "true must send the key as \"true\"."
  }
}

run "email_login_false_sends_false" {
  command = apply
  variables {
    dev_ai_email_login_enabled = false
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED == "false"
    error_message = "false must send the key as \"false\" (an explicit Owner choice)."
  }
}

# Missing input while Dev AI is on must stop the plan, not drop the key.
run "email_login_missing_is_refused_when_dev_ai_is_on" {
  command = plan
  variables {
    dev_ai_email_login_enabled = null
  }

  expect_failures = [aws_lambda_function.identity]
}

run "email_login_missing_is_fine_when_dev_ai_is_off" {
  command = apply
  variables {
    disconnect_enabled = false
    dev_ai_auth = {
      enabled = false
    }
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED")
    error_message = "With Dev AI off the key is not sent and no value is needed."
  }
}
