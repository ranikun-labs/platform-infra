# RPL-557, RPL-631: terms, disconnect audience, password reset and Google confirm routes.
# File-level variables describe a working Dev AI setup with every new input at its default.
# Each reject run breaks one rule of an otherwise accepted setup, so it fails for that reason only.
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

# This run uses no new input, so it also passes on the code before this change (checked on d632b74).
run "defaults_keep_environment_and_routes" {
  command = apply

  assert {
    condition = jsonencode(aws_lambda_function.identity[0].environment[0].variables) == jsonencode({
      PLATFORM_ENVIRONMENT                                = "dev"
      PLATFORM_IDENTITY_STORE                             = "dynamodb"
      PLATFORM_IDENTITY_ACCOUNT_STATUS_REGION             = "ap-northeast-2"
      PLATFORM_IDENTITY_ACCOUNT_STATUS_TABLE              = "dev-platform-account-status"
      PLATFORM_IDENTITY_HANDOFF_TABLE                     = "dev-platform-identity-handoff"
      PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS = "30"
      PLATFORM_IDENTITY_DISCONNECT_ENABLED                = "true"
      PLATFORM_IDENTITY_DEVAIAUTH_ENABLED                 = "true"
      PLATFORM_IDENTITY_DEVAIAUTH_ENVIRONMENT             = "dev"
      PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED           = "false"
      PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED      = "true"
      PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED          = "false"
      PLATFORM_IDENTITY_DEVAIAUTH_IDENTITYTABLE           = "reused-identity-table"
      PLATFORM_IDENTITY_DEVAIAUTH_ISSUER                  = "urn:test:issuer"
      PLATFORM_IDENTITY_DEVAIAUTH_AUDIENCE                = "test-aud"
      PLATFORM_IDENTITY_DEVAIAUTH_SIGNINGSECRETID         = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/x-AbCdEf"
      PLATFORM_IDENTITY_DEVAIAUTH_EMAILKEYSECRETID        = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/x-AbCdEf"
      PLATFORM_IDENTITY_DEVAIAUTH_EMAILKEYID              = "k1"
      PLATFORM_IDENTITY_DEVAIAUTH_SENDER                  = "dev"
      PLATFORM_IDENTITY_DEVAIAUTH_PENDINGWINDOWSECONDS    = "900"
      PLATFORM_IDENTITY_DEVAIAUTH_CODETTLSECONDS          = "600"
      PLATFORM_IDENTITY_DEVAIAUTH_MAXATTEMPTS             = "5"
      PLATFORM_IDENTITY_DEVAIAUTH_RESENDCOOLDOWNSECONDS   = "1"
      PLATFORM_IDENTITY_DEVAIAUTH_ALLOWEDORIGINS_0        = "https://fe.example.test"
      PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED      = "true"
      PLATFORM_IDENTITY_DEVAI_FEORIGIN                    = "https://fe.example.test"
      PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_0_CLIENTID   = "test-client"
      PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_0_NAME       = "Test Client"
      PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_0_SCOPESCAP  = "mcp:read"
    })
    error_message = "With default inputs the Lambda environment must be exactly these 28 keys and values."
  }
  assert {
    condition = join("\n", sort(keys(aws_apigatewayv2_route.identity))) == join("\n", sort(concat(var.api_route_keys, local.legal_route_keys, [
      "POST /api/v1/auth/dev-ai/disconnect/handoff",
      "OPTIONS /api/v1/auth/dev-ai/disconnect/handoff",
    ]))) && length(aws_apigatewayv2_route.identity) == 22
    error_message = "With default inputs the route addresses must be the same 20."
  }
}

run "blank_terms_count_as_unset" {
  command = plan
  variables {
    dev_ai_terms                  = "  "
    dev_ai_privacy_notice_version = ""
  }
  assert {
    condition     = length(local.signup_settings_env) == 0 && length(local.environment) == 29
    error_message = "Blank terms must send no key."
  }
}

# RPL-393: both keys exactly "catalog" pass the input checks and are sent as-is (the app reads the legal list).
run "catalog_on_both_keys_sends_catalog" {
  command = plan
  variables {
    dev_ai_terms                  = "catalog"
    dev_ai_privacy_notice_version = "catalog"
  }
  assert {
    condition = (
      local.environment.PLATFORM_IDENTITY_DEVAIAUTH_TERMS == "catalog" &&
      local.environment.PLATFORM_IDENTITY_DEVAIAUTH_PRIVACYNOTICEVERSION == "catalog"
    )
    error_message = "Both catalog keys must be sent as exactly catalog."
  }
}

run "signup_on_adds_two_terms_keys" {
  command = apply
  variables {
    dev_ai_signup_enabled         = true
    dev_ai_terms                  = "1.0|2026-01-01|reagree;1.1|2026-03-01|notice"
    dev_ai_privacy_notice_version = "1.0"
  }
  assert {
    condition = (
      aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED == "true" &&
      aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_TERMS == "1.0|2026-01-01|reagree;1.1|2026-03-01|notice" &&
      aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_PRIVACYNOTICEVERSION == "1.0" &&
      length(aws_lambda_function.identity[0].environment[0].variables) == 31
    )
    error_message = "Signup on must change the switch and add exactly TERMS and PRIVACYNOTICEVERSION."
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 22
    error_message = "Signup on must add no route."
  }
}

run "disconnect_audience_alone_adds_one_key" {
  command = plan
  variables {
    dev_ai_disconnect_audience = "devai-identity-disconnect"
  }
  assert {
    condition     = local.environment.PLATFORM_IDENTITY_DEVAIAUTH_DISCONNECTAUDIENCE == "devai-identity-disconnect" && length(local.environment) == 30 && length(aws_apigatewayv2_route.identity) == 22
    error_message = "The disconnect audience must add one key and no route."
  }
}

run "password_reset_on_adds_two_keys_and_four_routes" {
  command = apply
  variables {
    dev_ai_password_reset = { enabled = true, daily_mail_limit = 50 }
  }
  assert {
    condition = (
      aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_ENABLED == "true" &&
      aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_DAILYMAILLIMIT == "50" &&
      length(aws_lambda_function.identity[0].environment[0].variables) == 31
    )
    error_message = "Password reset on must add exactly ENABLED and DAILYMAILLIMIT."
  }
  assert {
    condition = join("\n", sort([for k in keys(aws_apigatewayv2_route.identity) : k if !contains(concat(var.api_route_keys, local.disconnect_route_keys, local.legal_route_keys), k)])) == join("\n", sort([
      "POST /api/v1/auth/dev-ai/password-reset/request",
      "OPTIONS /api/v1/auth/dev-ai/password-reset/request",
      "POST /api/v1/auth/dev-ai/password-reset/confirm",
      "OPTIONS /api/v1/auth/dev-ai/password-reset/confirm",
    ])) && length(aws_apigatewayv2_route.identity) == 26
    error_message = "Password reset on must keep the 20 routes and add exactly its 4."
  }
}

run "google_on_adds_ten_routes" {
  command = apply
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version = "1.0"
    dev_ai_disconnect_audience    = "devai-identity-disconnect"
    dev_ai_google                 = { create_secret = true, enabled = true, client_id = "test-google-client-id.apps.googleusercontent.com" }
  }
  assert {
    condition = join("\n", sort([for k in keys(aws_apigatewayv2_route.identity) : k if !contains(concat(var.api_route_keys, local.disconnect_route_keys, local.legal_route_keys), k)])) == join("\n", sort([
      "GET /api/v1/auth/dev-ai/google/signup",
      "OPTIONS /api/v1/auth/dev-ai/google/signup",
      "POST /api/v1/auth/dev-ai/google/signup/confirm",
      "OPTIONS /api/v1/auth/dev-ai/google/signup/confirm",
      "POST /api/v1/auth/dev-ai/google/signup/disconnect-access",
      "OPTIONS /api/v1/auth/dev-ai/google/signup/disconnect-access",
      "POST /api/v1/auth/dev-ai/consent/email-code/request",
      "OPTIONS /api/v1/auth/dev-ai/consent/email-code/request",
      "POST /api/v1/auth/dev-ai/consent/email-code/confirm",
      "OPTIONS /api/v1/auth/dev-ai/consent/email-code/confirm",
    ])) && length(aws_apigatewayv2_route.identity) == 32
    error_message = "Google on must keep the 20 routes and add exactly its 10. No link route."
  }
  assert {
    # 28 + three Google client keys + TERMS, PRIVACYNOTICEVERSION, DISCONNECTAUDIENCE.
    condition     = length(aws_lambda_function.identity[0].environment[0].variables) == 35 && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_DISCONNECTAUDIENCE == "devai-identity-disconnect"
    error_message = "Google on must send the client, terms and disconnect audience keys."
  }
}

run "everything_on" {
  command = apply
  variables {
    dev_ai_signup_enabled         = true
    dev_ai_terms                  = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version = "1.0"
    dev_ai_disconnect_audience    = "devai-identity-disconnect"
    dev_ai_google                 = { create_secret = true, enabled = true, client_id = "test-google-client-id.apps.googleusercontent.com" }
    dev_ai_password_reset         = { enabled = true, daily_mail_limit = 50 }
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 36 && length(aws_lambda_function.identity[0].environment[0].variables) == 37
    error_message = "Everything on must give 34 routes and 36 environment keys."
  }
  assert {
    condition     = alltrue([for k in keys(aws_apigatewayv2_route.identity) : can(regex("^(GET|POST|OPTIONS) /api/v1/auth/dev-ai/[a-z-]+(/[a-z-]+)*$", k)) && !strcontains(k, "/link")])
    error_message = "Every route must be exact and under dev-ai, and there must be no Google link route."
  }
}

# Turning a feature off without a route delete: the routes stay listed in api_route_keys at the same addresses.
run "routes_can_stay_when_reset_is_off" {
  command = plan
  variables {
    api_route_keys = [
      "POST /api/v1/auth/dev-ai/session/login",
      "POST /api/v1/auth/dev-ai/password-reset/request",
      "OPTIONS /api/v1/auth/dev-ai/password-reset/request",
      "POST /api/v1/auth/dev-ai/password-reset/confirm",
      "OPTIONS /api/v1/auth/dev-ai/password-reset/confirm",
    ]
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 9 && contains(keys(aws_apigatewayv2_route.identity), "POST /api/v1/auth/dev-ai/password-reset/request") && length(local.environment) == 29
    error_message = "Listed routes must stay while the reset switch is off."
  }
}

# ---- Rejected combinations
run "signup_without_terms_rejected" {
  command = plan
  variables {
    dev_ai_signup_enabled = true
  }
  expect_failures = [aws_lambda_function.identity]
}

run "terms_without_notice_rejected" {
  command = plan
  variables {
    dev_ai_terms = "1.0|2026-01-01|reagree"
  }
  expect_failures = [var.dev_ai_terms]
}

run "notice_without_terms_rejected" {
  command = plan
  variables {
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "notice_bad_form_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version = "1.0 beta"
  }
  expect_failures = [var.dev_ai_privacy_notice_version]
}

run "terms_impossible_date_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-02-30|reagree"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_date_shape_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-1-1|reagree"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_unknown_kind_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|agree"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_trailing_separator_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree;"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_wrong_order_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-03-01|reagree;1.1|2026-01-01|notice"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_same_date_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree;1.1|2026-01-01|notice"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "terms_duplicate_version_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree; 1.0|2026-03-01|notice"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

# RPL-393: catalog must be set on both keys. Each run sets only one of them.
run "catalog_terms_without_catalog_notice_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "catalog"
    dev_ai_privacy_notice_version = "1.0"
  }
  expect_failures = [var.dev_ai_terms]
}

run "catalog_notice_without_catalog_terms_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version = "catalog"
  }
  expect_failures = [var.dev_ai_terms]
}

run "disconnect_audience_other_value_rejected" {
  command = plan
  variables {
    dev_ai_disconnect_audience = "devai-identity-api"
  }
  expect_failures = [var.dev_ai_disconnect_audience]
}

run "google_without_terms_rejected" {
  command = plan
  variables {
    dev_ai_disconnect_audience = "devai-identity-disconnect"
    dev_ai_google              = { create_secret = true, enabled = true, client_id = "test-google-client-id.apps.googleusercontent.com" }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "google_without_disconnect_audience_rejected" {
  command = plan
  variables {
    dev_ai_terms                  = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version = "1.0"
    dev_ai_google                 = { create_secret = true, enabled = true, client_id = "test-google-client-id.apps.googleusercontent.com" }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "same_audience_twice_rejected" {
  command = plan
  variables {
    dev_ai_disconnect_audience  = "devai-identity-disconnect"
    dev_ai_email_login_enabled  = true
    dev_ai_email_signup_enabled = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "dev"
      issuer                  = "urn:test:issuer"
      audience                = "devai-identity-disconnect"
      email_key_id            = "k1"
      sender                  = "dev"
      allowed_origins         = ["https://fe.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "reset_without_limit_rejected" {
  command = plan
  variables {
    dev_ai_password_reset = { enabled = true }
  }
  expect_failures = [var.dev_ai_password_reset]
}

run "reset_zero_limit_rejected" {
  command = plan
  variables {
    dev_ai_password_reset = { enabled = true, daily_mail_limit = 0 }
  }
  expect_failures = [var.dev_ai_password_reset]
}

run "reset_fraction_limit_rejected" {
  command = plan
  variables {
    dev_ai_password_reset = { enabled = true, daily_mail_limit = 1.5 }
  }
  expect_failures = [var.dev_ai_password_reset]
}

run "reset_without_dev_ai_auth_rejected" {
  command = plan
  variables {
    disconnect_enabled    = false
    dev_ai_auth           = {}
    dev_ai_password_reset = { enabled = true, daily_mail_limit = 50 }
  }
  expect_failures = [aws_lambda_function.identity]
}

# RPL-393 (PR 263 platform-services): the public legal read is always on, with no switch. Exactly its GET and OPTIONS are added.
run "legal_current_route_is_exactly_get_and_options" {
  command = plan

  assert {
    condition     = contains(keys(aws_apigatewayv2_route.identity), "GET /api/v1/auth/dev-ai/legal/current") && contains(keys(aws_apigatewayv2_route.identity), "OPTIONS /api/v1/auth/dev-ai/legal/current")
    error_message = "The legal current route needs its GET and its OPTIONS preflight."
  }

  assert {
    condition     = join("\n", sort([for k in keys(aws_apigatewayv2_route.identity) : k if contains(local.legal_route_keys, k)])) == join("\n", sort(["GET /api/v1/auth/dev-ai/legal/current", "OPTIONS /api/v1/auth/dev-ai/legal/current"]))
    error_message = "Only the GET and OPTIONS pair may be the legal route set."
  }

  assert {
    condition     = length([for k in keys(aws_apigatewayv2_route.identity) : k if strcontains(k, "/legal/")]) == 2 && length(aws_apigatewayv2_route.identity) == 22
    error_message = "This file default (18 contract + disconnect pair) plus exactly the 2 legal routes is 22 routes. No other path."
  }
}
