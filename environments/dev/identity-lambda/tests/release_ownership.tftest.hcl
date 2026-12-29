# RPL-633: the release tool owns the function code and the live/document-hub alias versions. A plan must not move them back.
# Environment, memory and the other settings stay managed here, so a change to them must still show in the plan.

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
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  identity_lambda_enabled            = true
  lambda_filename                    = "platform-core-app-lambda.zip"
  lambda_source_code_hash            = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  account_status_clock_skew_seconds  = 30
  api_id                             = "abc123"
  identity_table_name                = "reused-identity-table"
  lambda_reserved_concurrency        = 10
  document_hub_account_check_enabled = true
  dev_ai_email_login_enabled         = true
  dev_ai_email_signup_enabled        = false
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

run "first_create" {
  command = apply

  assert {
    condition     = aws_lambda_alias.live[0].function_version == aws_lambda_function.identity[0].version
    error_message = "On first create the live alias points at the version published from this apply."
  }
  assert {
    condition     = aws_lambda_alias.document_hub[0].function_version == aws_lambda_function.identity[0].version
    error_message = "On first create the document-hub alias points at the version published from this apply (no tool moves it)."
  }
}

# Code artifact and its hash change (a new release by the tool). The function must not show an update for the code fields.
run "code_change_is_not_planned" {
  command = plan

  variables {
    lambda_filename         = "other-release.zip"
    lambda_source_code_hash = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
  }

  # ignore_changes keeps the prior state's code fields in the plan, so the artifact in the variables is not applied.
  assert {
    condition     = aws_lambda_function.identity[0].filename == "platform-core-app-lambda.zip" && aws_lambda_function.identity[0].source_code_hash == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    error_message = "A code artifact change must not reach the function plan: the release tool owns code (docs/dev-lambda-release.md 12.8)."
  }
}

# Environment and memory stay managed: a change must still be planned.
run "environment_change_is_planned" {
  command = plan

  variables {
    lambda_memory_mb            = 2048
    dev_ai_email_login_enabled  = true
    dev_ai_email_signup_enabled = false
    dev_ai_auth = {
      enabled                 = true
      environment             = "dev"
      issuer                  = "urn:test:issuer"
      audience                = "test-aud"
      email_key_id            = "k1"
      sender                  = "dev"
      allowed_origins         = ["https://fe2.example.test"]
      pending_window_seconds  = 900
      code_ttl_seconds        = 600
      max_attempts            = 5
      resend_cooldown_seconds = 1
    }
  }

  # Environment (an origin key) and memory are managed here, so both must show in the planned function.
  assert {
    condition     = aws_lambda_function.identity[0].environment[0].variables.PLATFORM_IDENTITY_DEVAIAUTH_ALLOWEDORIGINS_0 == "https://fe2.example.test"
    error_message = "An environment change must still be planned on the function."
  }
  assert {
    condition     = aws_lambda_function.identity[0].memory_size == 2048
    error_message = "Memory must still be planned on the function."
  }
}

# Source check (mock providers do not model a publish, so a plan cannot show an alias moving). Each alias block must carry
# ignore_changes = [function_version] by itself: the check reads the block text, not a phrase found anywhere in the file.
run "alias_blocks_ignore_function_version" {
  command = plan

  assert {
    condition     = length(aws_lambda_alias.live) == 1 && length(regexall("(?s)resource \"aws_lambda_alias\" \"live\" \\{.*?\\n\\}\\n", file("main.tf"))) == 1 && strcontains(one(regexall("(?s)resource \"aws_lambda_alias\" \"live\" \\{.*?\\n\\}\\n", file("main.tf"))), "ignore_changes = [function_version]")
    error_message = "The live alias block must have its own lifecycle ignore_changes = [function_version] (docs/dev-lambda-release.md 12.8)."
  }
  assert {
    condition     = length(aws_lambda_alias.document_hub) == 1 && length(regexall("(?s)resource \"aws_lambda_alias\" \"document_hub\" \\{.*?\\n\\}\\n", file("main.tf"))) == 1 && strcontains(one(regexall("(?s)resource \"aws_lambda_alias\" \"document_hub\" \\{.*?\\n\\}\\n", file("main.tf"))), "ignore_changes = [function_version]")
    error_message = "The document_hub alias block must have its own lifecycle ignore_changes = [function_version] (docs/dev-lambda-release.md 12.7, 12.8)."
  }
}
