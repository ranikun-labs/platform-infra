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
    condition     = length(aws_lambda_function.identity) == 0 && length(aws_iam_role.identity) == 0 && length(aws_secretsmanager_secret.devai_signing) == 0 && length(aws_secretsmanager_secret.devai_email_hmac) == 0 && length(aws_dynamodb_table.identity) == 0 && length(aws_apigatewayv2_integration.identity) == 0 && length(aws_apigatewayv2_route.identity) == 0 && length(aws_cloudwatch_log_group.identity) == 0 && length(aws_secretsmanager_secret.upstash) == 0 && length(aws_iam_role_policy.logs) == 0 && length(aws_iam_role_policy.account_status) == 0 && length(aws_iam_role_policy.handoff) == 0 && length(aws_iam_role_policy.identity_table) == 0 && length(aws_iam_role_policy.secrets) == 0 && length(aws_iam_role_policy.ses) == 0 && length(aws_lambda_alias.live) == 0 && length(aws_lambda_permission.api) == 0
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
    condition     = strcontains(aws_lambda_permission.api[0].source_arn, "/api/v1/auth/dev-ai/") && !endswith(aws_lambda_permission.api[0].source_arn, "/*/*/*")
    error_message = "Invoke permission must be limited to the dev-ai path."
  }
  assert {
    condition     = aws_apigatewayv2_integration.identity[0].payload_format_version == "1.0" && length(aws_apigatewayv2_route.identity) == 18
    error_message = "Integration must use payload 1.0 (AwsProxyRequest handler) and the default must be exactly the 18 contract routes."
  }
  assert {
    condition     = length(aws_dynamodb_table.identity) == 0 && length(aws_iam_role_policy.identity_table) == 0 && length(aws_iam_role_policy.ses) == 0
    error_message = "Identity table and SES grants are off unless explicitly configured."
  }
  assert {
    condition     = length(aws_secretsmanager_secret.devai_signing) == 1 && length(aws_secretsmanager_secret.devai_email_hmac) == 1 && length(aws_secretsmanager_secret.upstash) == 0
    error_message = "Two secret shells are defined by default (no values). The Upstash shell is opt-in."
  }
}

run "identity_table_and_ses" {
  # Plan only: prevent_destroy on the table blocks the mock apply teardown.
  command = plan

  variables {
    identity_lambda_enabled     = true
    create_identity_table       = true
    identity_table_name         = "identity-test-table"
    dev_ai_email_login_enabled  = true
    dev_ai_email_signup_enabled = false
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
    }
    lambda_s3_bucket                  = "artifact-bucket"
    lambda_s3_key                     = "identity/app.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_configuration_set_arn         = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/notify-example-test"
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

run "table_survives_lambda_switch_off" {
  command = plan

  variables {
    identity_lambda_enabled = false
    create_identity_table   = true
    identity_table_name     = "identity-test-table"
  }

  assert {
    condition     = length(aws_dynamodb_table.identity) == 1 && length(aws_lambda_function.identity) == 0 && length(aws_iam_role_policy.identity_table) == 0
    error_message = "The identity table must not depend on the Lambda switch, so rollback never plans its destruction."
  }
}

run "iam_least_privilege" {
  command = plan

  variables {
    create_identity_table     = true
    identity_table_name       = "identity-test-table"
    ses_identity_arn          = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_configuration_set_arn = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/notify-example-test"
    ses_from_address          = "no-reply@notify.example.test"
  }

  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.logs, data.aws_iam_policy_document.account_status, data.aws_iam_policy_document.handoff,
        data.aws_iam_policy_document.identity_table, data.aws_iam_policy_document.secrets, data.aws_iam_policy_document.ses,
      ] : alltrue([for st in d.statement : alltrue([for a in st.actions : !contains(["dynamodb:Query", "dynamodb:Scan", "dynamodb:DeleteItem", "dynamodb:BatchWriteItem", "kms:Sign"], a) && !endswith(a, ":*") && a != "*"])])
    ])
    error_message = "No Query, Scan, Delete, kms:Sign or wildcard action anywhere."
  }
  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.account_status, data.aws_iam_policy_document.handoff,
        data.aws_iam_policy_document.identity_table, data.aws_iam_policy_document.secrets, data.aws_iam_policy_document.ses,
      ] : alltrue([for st in d.statement : alltrue([for r in st.resources : !strcontains(r, "*")])])
    ])
    error_message = "Only the log stream resource may contain a wildcard; every other resource is exact."
  }
  assert {
    condition     = alltrue([for st in data.aws_iam_policy_document.logs.statement : alltrue([for r in st.resources : endswith(r, ":log-group:/aws/lambda/ranikun-platform-dev-identity:*")])])
    error_message = "Log permissions must be limited to the function's own log group."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.account_status.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"])]
    error_message = "Account status must be exactly GetItem, PutItem, UpdateItem, ConditionCheckItem."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.handoff.statement : toset(st.actions)] == [toset(["dynamodb:PutItem"])]
    error_message = "Handoff must be exactly PutItem."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.identity_table.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"])]
    error_message = "Identity table must be exactly GetItem, PutItem, UpdateItem, ConditionCheckItem."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.secrets.statement : toset(st.actions)] == [toset(["secretsmanager:GetSecretValue"])]
    error_message = "Secrets must be exactly GetSecretValue."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.ses.statement : toset(st.actions)] == [toset(["ses:SendEmail"])]
    error_message = "SES must be exactly SendEmail (the app calls SesV2 SendEmail only)."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.logs.statement : toset(st.actions)] == [toset(["logs:CreateLogStream", "logs:PutLogEvents"])]
    error_message = "Logs must be exactly CreateLogStream and PutLogEvents."
  }
  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.logs, data.aws_iam_policy_document.account_status, data.aws_iam_policy_document.handoff,
        data.aws_iam_policy_document.identity_table, data.aws_iam_policy_document.secrets, data.aws_iam_policy_document.ses,
      ] : alltrue([for st in d.statement : alltrue([for a in st.actions : !strcontains(a, "*")])])
    ])
    error_message = "No action string may contain a wildcard (for example dynamodb:*Item)."
  }
  assert {
    condition     = alltrue([for st in data.aws_iam_policy_document.ses.statement : length(st.condition) == 1])
    error_message = "SES must carry the ses:FromAddress condition."
  }
}

run "rejects_env_bypass_attempts" {
  command = plan

  variables {
    extra_environment = { JAVA_TOOL_OPTIONS = "-Dx=1" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_spring_json_env" {
  command = plan

  variables {
    extra_environment = { SPRING_APPLICATION_JSON = "{}" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_platform_opts_env" {
  command = plan

  variables {
    extra_environment = { PLATFORM_JVM_OPTS = "-Dx=1" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_secret_suffix_bypass" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_DB_PASSWORD = "x" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_credential_in_value" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_UPSTREAM_URL = "rediss://user:pw@host:6379" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_relaxed_binding_endpoint_override" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_ACCOUNTSTATUS_ENDPOINTOVERRIDE = "http://localhost:8000" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_relaxed_binding_enabled" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_ACCOUNTSTATUS_ENABLED = "false" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_relaxed_binding_store" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_STORE = "memory" }
  }
  expect_failures = [var.extra_environment]
}

run "rejects_query_token_in_value" {
  command = plan

  variables {
    extra_environment = { PLATFORM_IDENTITY_UPSTREAM_URL = "https://host/path?token=abc" }
  }
  expect_failures = [var.extra_environment]
}

run "empty_extra_environment_is_accepted" {
  command = plan

  variables {
    extra_environment = {}
  }
}

# The app refuses to start outside 10..30 (contract O-2).
run "rejects_clock_skew_above_maximum" {
  command = plan

  variables {
    account_status_clock_skew_seconds = 31
  }
  expect_failures = [var.account_status_clock_skew_seconds]
}

run "rejects_clock_skew_below_minimum" {
  command = plan

  variables {
    account_status_clock_skew_seconds = 9
  }
  expect_failures = [var.account_status_clock_skew_seconds]
}

run "accepts_minimum_clock_skew" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 10
    api_id                            = "abc123"
  }

  assert {
    condition     = local.environment.PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS == "10"
    error_message = "10 seconds, the app minimum, must be accepted and sent."
  }
}

run "accepts_maximum_clock_skew" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
  }

  assert {
    condition     = local.environment.PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS == "30"
    error_message = "30 seconds, the app maximum, must be accepted and sent."
  }
}

run "identity_table_reused_gets_grant" {
  # Reused table (create_identity_table = false): the item grant must still attach.
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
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
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_table) == 1 && length(aws_dynamodb_table.identity) == 0
    error_message = "A reused identity table must get the item grant without the root creating it."
  }
}

run "devai_enabled_rejects_prod_environment" {
  command = plan

  variables {
    identity_lambda_enabled     = true
    identity_table_name         = "reused-identity-table"
    dev_ai_email_login_enabled  = true
    dev_ai_email_signup_enabled = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "prod"
      issuer                  = "urn:test:issuer"
      audience                = "test-aud"
      email_key_id            = "k1"
      sender                  = "dev"
      allowed_origins         = ["https://fe.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }
  expect_failures = [var.dev_ai_auth]
}

run "devai_enabled_rejects_zero_cooldown" {
  command = plan

  variables {
    dev_ai_auth = {
      resend_cooldown_seconds = 0
    }
  }
  expect_failures = [var.dev_ai_auth]
}

run "devai_enabled_rejects_clock_skew_over_30" {
  command = plan

  variables {
    dev_ai_auth = {
      token_clock_skew_seconds = 31
    }
  }
  expect_failures = [var.dev_ai_auth]
}

run "devai_enabled_without_owner_values_fails" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_email_login_enabled        = true
    dev_ai_email_signup_enabled       = false
    dev_ai_auth = {
      enabled = true
    }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "consent_without_clients_fails" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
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
    }
    identity_table_name = "reused-identity-table"
  }
  expect_failures = [aws_lambda_function.identity]
}

run "devai_enabled_full_wiring" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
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

  assert {
    condition     = contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_EMAILKEYSECRETID") && contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_SIGNINGSECRETID")
    error_message = "Signing and email HMAC secret ID settings must both be present (the mock gives equal ARNs, so only presence is checked here)."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_STORE == "dynamodb" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ALLOWEDORIGINS_0 == "https://fe.example.test" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_0_SCOPESCAP == "mcp:read"
    error_message = "Dev AI store, origin and consent client keys must be wired from dev_ai_auth."
  }
  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_SESFROMADDRESS") && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_ENVIRONMENT == "dev"
    error_message = "Dev sender sets no SES from-address and PLATFORM_ENVIRONMENT stays dev."
  }
  assert {
    condition     = length(aws_secretsmanager_secret.devai_email_hmac) == 1
    error_message = "The email HMAC key needs its own secret shell."
  }
}

run "identity_table_grant_off_without_devai" {
  # Dev AI off: the identity table is not granted even when its name is known (no Dev AI route reaches it).
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_table) == 0
    error_message = "The identity table grant must follow dev_ai_auth.enabled."
  }
}

run "devai_ses_requires_from_address" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_configuration_set_arn         = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/notify-example-test"
    dev_ai_email_login_enabled        = true
    dev_ai_email_signup_enabled       = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "dev"
      issuer                  = "urn:test:issuer"
      audience                = "test-aud"
      email_key_id            = "k1"
      sender                  = "ses"
      allowed_origins         = ["https://fe.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "upstash_secret_is_opt_in" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    create_upstash_secret             = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
  }

  assert {
    condition     = length(aws_secretsmanager_secret.upstash) == 1
    error_message = "create_upstash_secret = true must create the shell."
  }
}

# ---- Google login (RPL-557). Off by default; the plan of an existing Dev AI setup must not change.

run "google_default_off_adds_nothing" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
  }

  assert {
    condition     = length(aws_secretsmanager_secret.devai_google_client) == 0
    error_message = "Default dev_ai_google must create no Google secret shell."
  }
  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED") && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTID") && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTSECRETID") && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_REDIRECTURI")
    error_message = "With Dev AI off, the Lambda must get no Google keys."
  }
}

run "google_secret_only_keeps_flag_false" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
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
    }
    dev_ai_google = {
      create_secret = true
    }
  }

  assert {
    condition     = length(aws_secretsmanager_secret.devai_google_client) == 1
    error_message = "create_secret = true must create the Google secret shell."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED == "false"
    error_message = "Dev AI on with Google disabled must set ENABLED=false."
  }
  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTID") && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTSECRETID") && !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_REDIRECTURI")
    error_message = "Google client keys are set only when enabled = true."
  }
}

run "google_enabled_wires_client_and_secret" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_disconnect_audience        = "devai-identity-disconnect"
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
    dev_ai_google = {
      create_secret = true
      enabled       = true
      client_id     = "test-google-client-id.apps.googleusercontent.com"
    }
  }

  assert {
    condition     = length(aws_secretsmanager_secret.devai_google_client) == 1
    error_message = "enabled = true needs the Google secret shell."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED == "true" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTID == "test-google-client-id.apps.googleusercontent.com"
    error_message = "enabled = true must set ENABLED=true and the client ID."
  }
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTSECRETID == aws_secretsmanager_secret.devai_google_client[0].arn && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_REDIRECTURI == "https://api.devai.ranikunlabs.com/api/v1/auth/dev-ai/google/callback"
    error_message = "CLIENTSECRETID must be the shell ARN and REDIRECTURI must default to the DEV callback."
  }
}

run "google_enabled_without_secret_shell_rejected" {
  command = plan

  variables {
    identity_lambda_enabled = true
    dev_ai_google = {
      enabled   = true
      client_id = "test-google-client-id.apps.googleusercontent.com"
    }
  }
  expect_failures = [var.dev_ai_google]
}

run "google_enabled_without_client_id_rejected" {
  command = plan

  variables {
    identity_lambda_enabled = true
    dev_ai_google = {
      create_secret = true
      enabled       = true
    }
  }
  expect_failures = [var.dev_ai_google]
}

run "google_redirect_must_be_https" {
  command = plan

  variables {
    dev_ai_google = {
      redirect_uri = "http://api.devai.ranikunlabs.com/api/v1/auth/dev-ai/google/callback"
    }
  }
  expect_failures = [var.dev_ai_google]
}

run "google_enabled_requires_dev_ai_auth" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_disconnect_audience        = "devai-identity-disconnect"
    dev_ai_google = {
      create_secret = true
      enabled       = true
      client_id     = "test-google-client-id.apps.googleusercontent.com"
    }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "google_enabled_without_fe_origin_rejected" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_disconnect_audience        = "devai-identity-disconnect"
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
    }
    dev_ai_google = {
      create_secret = true
      enabled       = true
      client_id     = "test-google-client-id.apps.googleusercontent.com"
    }
  }
  expect_failures = [aws_lambda_function.identity]
}

run "google_enabled_whitespace_client_id_rejected" {
  command = plan

  variables {
    identity_lambda_enabled = true
    dev_ai_google = {
      create_secret = true
      enabled       = true
      client_id     = "   "
    }
  }
  expect_failures = [var.dev_ai_google]
}

# ---- RPL-450: exact route keys (no catch-all), disconnect/handoff gate, OPTIONS allowed, ANY and {proxy+} rejected.
run "exact_routes_default_is_18_paths" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 18
    error_message = "Default must create exactly 18 exact routes (8 POST + 8 OPTIONS + 2 GET)."
  }
  assert {
    condition     = alltrue([for k in keys(aws_apigatewayv2_route.identity) : !strcontains(k, "ANY") && !strcontains(k, "proxy") && !strcontains(k, "$default") && !strcontains(k, "*")])
    error_message = "No ANY, {proxy+}, $default or wildcard route may be created."
  }
  assert {
    condition     = contains(keys(aws_apigatewayv2_route.identity), "POST /api/v1/auth/dev-ai/session/login") && contains(keys(aws_apigatewayv2_route.identity), "OPTIONS /api/v1/auth/dev-ai/session/login") && contains(keys(aws_apigatewayv2_route.identity), "GET /api/v1/auth/dev-ai/google/callback")
    error_message = "Contract paths must be present with their methods."
  }
  assert {
    condition     = !contains(keys(aws_apigatewayv2_route.identity), "POST /api/v1/auth/dev-ai/disconnect/handoff") && !contains(keys(aws_apigatewayv2_route.identity), "OPTIONS /api/v1/auth/dev-ai/disconnect/handoff")
    error_message = "disconnect/handoff POST and OPTIONS must both be absent while disconnect_enabled is false (default)."
  }
}

run "disconnect_handoff_route_gated" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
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
    }
  }

  assert {
    condition     = contains(keys(aws_apigatewayv2_route.identity), "POST /api/v1/auth/dev-ai/disconnect/handoff") && contains(keys(aws_apigatewayv2_route.identity), "OPTIONS /api/v1/auth/dev-ai/disconnect/handoff") && length(aws_apigatewayv2_route.identity) == 20
    error_message = "With disconnect_enabled = true the browser handoff pair (POST + OPTIONS) is added on top of the 18 contract routes (20 total)."
  }
  assert {
    condition     = !contains(keys(aws_apigatewayv2_route.identity), "GET /api/v1/auth/dev-ai/disconnect/handoff") && alltrue([for k in keys(aws_apigatewayv2_route.identity) : !strcontains(k, "ANY")])
    error_message = "Only POST and OPTIONS are added for handoff; no GET and no ANY."
  }
}

run "options_route_accepted" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    api_route_keys                    = ["OPTIONS /api/v1/auth/dev-ai/signup"]
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 1 && contains(keys(aws_apigatewayv2_route.identity), "OPTIONS /api/v1/auth/dev-ai/signup")
    error_message = "OPTIONS on an exact dev-ai path must be accepted."
  }
}

run "rejects_any_method" {
  command = plan

  variables {
    api_route_keys = ["ANY /api/v1/auth/dev-ai/signup"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_proxy_route" {
  command = plan

  variables {
    api_route_keys = ["POST /api/v1/auth/dev-ai/{proxy+}"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_default_route" {
  command = plan

  variables {
    api_route_keys = ["$default"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_wildcard_route" {
  command = plan

  variables {
    api_route_keys = ["GET /api/v1/auth/dev-ai/google/*"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_trailing_slash_route" {
  command = plan

  variables {
    api_route_keys = ["POST /api/v1/auth/dev-ai/signup/"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_dot_dot_segment_route" {
  command = plan

  variables {
    api_route_keys = ["POST /api/v1/auth/dev-ai/../admin"]
  }
  expect_failures = [var.api_route_keys]
}

run "rejects_percent_encoded_route" {
  command = plan

  variables {
    api_route_keys = ["POST /api/v1/auth/dev-ai/session%2Flogin"]
  }
  expect_failures = [var.api_route_keys]
}

run "reserved_concurrency_10_accepted" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    lambda_reserved_concurrency       = 10
  }

  assert {
    condition     = aws_lambda_function.identity[0].reserved_concurrent_executions == 10
    error_message = "DEV initial reserved concurrency candidate (10) must be passed through."
  }
}

run "rejects_reserved_concurrency_zero" {
  command = plan

  variables {
    lambda_reserved_concurrency = 0
  }
  expect_failures = [var.lambda_reserved_concurrency]
}

run "rejects_reserved_concurrency_over_50" {
  command = plan

  variables {
    lambda_reserved_concurrency = 51
  }
  expect_failures = [var.lambda_reserved_concurrency]
}

run "ses_identity_requires_configuration_set" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_from_address                  = "no-reply@notify.example.test"
  }
  expect_failures = [var.ses_configuration_set_arn]
}

run "ses_configuration_set_rejects_wildcard" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_configuration_set_arn         = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/*"
    ses_from_address                  = "no-reply@notify.example.test"
  }
  expect_failures = [var.ses_configuration_set_arn]
}

run "ses_policy_grants_identity_and_configuration_set" {
  command = plan

  variables {
    identity_lambda_enabled           = true
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    ses_identity_arn                  = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_configuration_set_arn         = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/notify-example-test"
    ses_from_address                  = "no-reply@notify.example.test"
  }

  assert {
    condition     = toset(one(data.aws_iam_policy_document.ses.statement).resources) == toset([var.ses_identity_arn, var.ses_configuration_set_arn]) && !anytrue([for r in one(data.aws_iam_policy_document.ses.statement).resources : strcontains(r, "*")])
    error_message = "SES policy must list exactly the identity and configuration-set ARNs, no wildcard."
  }
}

# RPL-450: signup switch. The app default is open, so the key must always be sent and must be false unless set to true.
run "signup_closed_by_default" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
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
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED == "false" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ENABLED == "true"
    error_message = "Without a value, signup must be sent as false while Dev AI stays on."
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 18
    error_message = "The signup switch must not change the routes (login, refresh and logout stay reachable)."
  }
}

run "signup_null_stays_closed" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_signup_enabled             = null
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
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED == "false" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ENABLED == "true"
    error_message = "null must close signup, not drop the key."
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 18
    error_message = "The signup switch must not change the routes (login, refresh and logout stay reachable)."
  }
}

run "signup_false_is_closed" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_signup_enabled             = false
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
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED == "false" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ENABLED == "true"
    error_message = "false must close signup while Dev AI stays on."
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 18
    error_message = "The signup switch must not change the routes (login, refresh and logout stay reachable)."
  }
}

run "signup_true_opens" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_signup_enabled             = true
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
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED == "true" && aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ENABLED == "true"
    error_message = "true must open signup."
  }
  assert {
    condition     = length(aws_apigatewayv2_route.identity) == 18
    error_message = "The signup switch must not change the routes (login, refresh and logout stay reachable)."
  }
}

# RPL-642: Dev AI mail format. null (default) sends no key, so the app default applies and nothing changes.
run "verification_mail_default_adds_no_key" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_signup_enabled             = true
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
    }
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.identity[0].environment[0].variables), "PLATFORM_IDENTITY_DEVAIAUTH_VERIFICATIONMAIL")
    error_message = "With verification_mail unset the Lambda must get no VERIFICATIONMAIL key (default behavior unchanged)."
  }
}

run "verification_mail_html_is_passed_through" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_signup_enabled             = true
    dev_ai_email_login_enabled        = true
    dev_ai_email_signup_enabled       = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "dev"
      issuer                  = "urn:test:issuer"
      audience                = "test-aud"
      email_key_id            = "k1"
      sender                  = "dev"
      verification_mail       = "html"
      allowed_origins         = ["https://fe.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_VERIFICATIONMAIL == "html"
    error_message = "verification_mail = html must be sent as PLATFORM_IDENTITY_DEVAIAUTH_VERIFICATIONMAIL = html."
  }
}

run "verification_mail_html_image_is_accepted" {
  command = apply

  variables {
    identity_lambda_enabled           = true
    identity_table_name               = "reused-identity-table"
    lambda_filename                   = "x.zip"
    lambda_source_code_hash           = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    account_status_clock_skew_seconds = 30
    api_id                            = "abc123"
    dev_ai_terms                      = "1.0|2026-01-01|reagree"
    dev_ai_privacy_notice_version     = "1.0"
    dev_ai_signup_enabled             = true
    dev_ai_email_login_enabled        = true
    dev_ai_email_signup_enabled       = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "dev"
      issuer                  = "urn:test:issuer"
      audience                = "test-aud"
      email_key_id            = "k1"
      sender                  = "dev"
      verification_mail       = "html-image"
      allowed_origins         = ["https://fe.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }

  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_VERIFICATIONMAIL == "html-image"
    error_message = "verification_mail = html-image must be sent as is."
  }
}

run "verification_mail_rejects_unknown_value" {
  command = plan

  variables {
    dev_ai_auth = {
      verification_mail = "plain"
    }
  }
  expect_failures = [var.dev_ai_auth]
}

run "verification_mail_rejects_wrong_case" {
  command = plan

  variables {
    dev_ai_auth = {
      verification_mail = "HTML"
    }
  }
  expect_failures = [var.dev_ai_auth]
}

run "verification_mail_rejects_empty_string" {
  command = plan

  variables {
    dev_ai_auth = {
      verification_mail = ""
    }
  }
  expect_failures = [var.dev_ai_auth]
}
