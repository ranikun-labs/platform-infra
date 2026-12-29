# RPL-673: the email signup switch (PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED). Mocked, no AWS call.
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



# Sent only when true. Absent when false (the app default is off).
run "signup_false_sends_no_key" {
  command = apply
  variables {
    dev_ai_email_signup_enabled = false
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED")
    error_message = "false must send no signup key (absent = the app default, closed)."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED == "true"
    error_message = "the email login key must stay as it was."
  }
}

run "signup_true_sends_true" {
  command = apply
  variables {
    dev_ai_email_signup_enabled = true
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED == "true"
    error_message = "true must send the signup key as \"true\"."
  }
}

# Missing while Dev AI is on: refused at plan.
run "signup_missing_is_refused_when_dev_ai_is_on" {
  command = plan
  variables {
    dev_ai_email_signup_enabled = null
  }

  expect_failures = [aws_lambda_function.identity]
}

# Wrong combination: signup on with email login off.
run "signup_true_without_login_is_refused" {
  command = plan
  variables {
    dev_ai_email_signup_enabled = true
    dev_ai_email_login_enabled  = false
  }

  expect_failures = [aws_lambda_function.identity]
}

# Wrong combination: signup on with Dev AI off.
run "signup_true_with_dev_ai_off_is_refused" {
  command = plan
  variables {
    dev_ai_email_signup_enabled = true
    disconnect_enabled          = false
    dev_ai_auth = {
      enabled = false
    }
  }

  expect_failures = [aws_lambda_function.identity]
}

# Dev AI off: the signup input is not needed and no key is sent.
run "signup_missing_is_fine_when_dev_ai_is_off" {
  command = apply
  variables {
    disconnect_enabled          = false
    dev_ai_email_signup_enabled = null
    dev_ai_auth = {
      enabled = false
    }
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED")
    error_message = "With Dev AI off no signup key is sent."
  }
}
