# RPL-633: the hub role calls one Identity alias, behind its own switch. Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  aws_account_id           = "111122223333"
  max_write_request_units  = 100
  max_read_request_units   = 50
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub"
  lambda_handler           = "example.Handler::handleRequest"
  lambda_s3_bucket         = "artifact-bucket"
  lambda_s3_key            = "document-hub/app.zip"
  lambda_source_code_hash  = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency     = 5
  alarm_topic_arns         = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
  # Approved hub settings (RPL-633), required once the hub is on. Full set: limits_env.tftest.hcl.
  environment = {
    PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS  = "https://devai.ranikunlabs.com"
    PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES     = "10485760"
    PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES        = "30"
    PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS         = "200"
    PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES     = "102400"
    PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE      = "60"
    PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = "20"
    PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY    = "500"
    PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = "10"
    PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY    = "100"
    PLATFORM_DOCUMENT_HUB_WRITES                = "enabled"
  }
}

run "switch_alone_creates_nothing" {
  command = plan

  variables {
    identity_invoke_enabled = true
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_invoke) + length(aws_iam_role.document_hub) + length(aws_dynamodb_table.document_hub) == 0
    error_message = "The invoke switch must create nothing while the hub is off."
  }
}

run "hub_without_the_switch_cannot_call_identity" {
  command = plan

  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
  }

  assert {
    condition     = length(aws_iam_role.document_hub) == 1 && length(aws_iam_role_policy.identity_invoke) == 0
    error_message = "The function alone must not get an invoke permission."
  }
}

run "exact_identity_alias" {
  command = plan

  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    identity_invoke_enabled       = true
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.identity_invoke[0].policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid      = "IdentityAccountCheckInvoke"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-platform-dev-identity:document-hub"]
      }]
    }))
    error_message = "The role may invoke only the document-hub alias of the Identity Lambda."
  }
}
