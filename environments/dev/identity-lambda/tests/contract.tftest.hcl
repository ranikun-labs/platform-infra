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
    condition     = length(aws_lambda_function.identity) == 0 && length(aws_iam_role.identity) == 0 && length(aws_secretsmanager_secret.devai_signing) == 0 && length(aws_dynamodb_table.identity) == 0 && length(aws_apigatewayv2_integration.identity) == 0 && length(aws_apigatewayv2_route.identity) == 0 && length(aws_cloudwatch_log_group.identity) == 0 && length(aws_secretsmanager_secret.upstash) == 0 && length(aws_iam_role_policy.logs) == 0 && length(aws_iam_role_policy.account_status) == 0 && length(aws_iam_role_policy.handoff) == 0 && length(aws_iam_role_policy.identity_table) == 0 && length(aws_iam_role_policy.secrets) == 0 && length(aws_iam_role_policy.ses) == 0 && length(aws_lambda_alias.live) == 0 && length(aws_lambda_permission.api) == 0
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

run "table_survives_lambda_switch_off" {
  command = plan

  variables {
    identity_lambda_enabled = false
    create_identity_table   = true
  }

  assert {
    condition     = length(aws_dynamodb_table.identity) == 1 && length(aws_lambda_function.identity) == 0 && length(aws_iam_role_policy.identity_table) == 0
    error_message = "The identity table must not depend on the Lambda switch, so rollback never plans its destruction."
  }
}

run "iam_least_privilege" {
  command = plan

  variables {
    create_identity_table = true
    ses_identity_arn      = "arn:aws:ses:ap-northeast-2:111122223333:identity/notify.example.test"
    ses_from_address      = "no-reply@notify.example.test"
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
    condition     = [for st in data.aws_iam_policy_document.account_status.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"])]
    error_message = "Account status must be exactly GetItem, PutItem, UpdateItem."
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
    condition     = [for st in data.aws_iam_policy_document.ses.statement : toset(st.actions)] == [toset(["ses:SendEmail", "ses:SendRawEmail"])]
    error_message = "SES must be exactly SendEmail and SendRawEmail."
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

run "rejects_clock_skew_out_of_range" {
  command = plan

  variables {
    account_status_clock_skew_seconds = 301
  }
  expect_failures = [var.account_status_clock_skew_seconds]
}
