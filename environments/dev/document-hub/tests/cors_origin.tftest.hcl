# RPL-633: the hub's allowed origin. The function answers CORS for the web alias, so with the function on the value must be
# exactly the approved origin. The switch is document_hub_function_enabled. Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  document_hub_enabled     = true
  aws_account_id           = "111122223333"
  max_write_request_units  = 100
  max_read_request_units   = 50
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/document-hub-test"
  lambda_handler           = "example.Handler::handleRequest"
  lambda_s3_bucket         = "artifact-bucket"
  lambda_s3_key            = "document-hub/app.zip"
  lambda_source_code_hash  = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency     = 5
  alarm_topic_arns         = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
  environment = {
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

run "function_off_without_origin_passes" {
  command = plan
  variables {
    document_hub_function_enabled = false
  }
}

run "function_on_without_origin_is_refused" {
  command = plan
  variables {
    document_hub_function_enabled = true
  }
  expect_failures = [aws_lambda_function.document_hub[0]]
}

run "function_on_empty_origin_is_refused" {
  command = plan
  variables {
    document_hub_function_enabled = true
    environment = {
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
      PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS  = ""
    }
  }
  expect_failures = [aws_lambda_function.document_hub[0]]
}

run "function_on_wildcard_origin_is_refused" {
  command = plan
  variables {
    document_hub_function_enabled = true
    environment = {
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
      PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS  = "*"
    }
  }
  expect_failures = [var.environment]
}

run "function_on_exact_origin_passes" {
  command = plan
  variables {
    document_hub_function_enabled = true
    environment = {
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
      PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS  = "https://devai.ranikunlabs.com"
    }
  }
  assert {
    condition     = aws_lambda_function.document_hub[0].environment[0].variables["PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS"] == "https://devai.ranikunlabs.com"
    error_message = "With the function on, the approved origin must reach the function environment."
  }
}
