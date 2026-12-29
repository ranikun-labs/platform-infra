# RPL-633: SnapStart block exists only when snap_start_enabled is true. Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  aws_account_id                = "111122223333"
  max_write_request_units       = 100
  max_read_request_units        = 50
  permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub"
  lambda_handler                = "example.Handler::handleRequest"
  lambda_s3_bucket              = "artifact-bucket"
  lambda_s3_key                 = "document-hub/app.zip"
  lambda_source_code_hash       = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency          = 0
  alarm_topic_arns              = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
  document_hub_enabled          = true
  document_hub_function_enabled = true
  # Approved hub settings (RPL-633). Full set: limits_env.tftest.hcl.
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

run "off_means_no_block" {
  command = plan

  variables {
    snap_start_enabled = false
  }

  assert {
    condition     = length(aws_lambda_function.document_hub[0].snap_start) == 0
    error_message = "With SnapStart off there must be no snap_start block (a block with None drifts on every plan)."
  }
}

run "on_means_one_published_block" {
  command = plan

  variables {
    snap_start_enabled = true
  }

  assert {
    condition     = length(aws_lambda_function.document_hub[0].snap_start) == 1 && aws_lambda_function.document_hub[0].snap_start[0].apply_on == "PublishedVersions"
    error_message = "With SnapStart on there must be exactly one block, apply_on PublishedVersions."
  }

  assert {
    condition     = aws_lambda_function.document_hub[0].publish
    error_message = "SnapStart on PublishedVersions needs published versions; publish must stay true."
  }
}

run "on_keeps_the_concurrency_cap_and_aliases_out_of_the_plan" {
  command = plan

  variables {
    snap_start_enabled = true
  }

  assert {
    condition     = aws_lambda_function.document_hub[0].reserved_concurrent_executions == 0
    error_message = "SnapStart must not change the reserved concurrency cap (0 in this test input)."
  }
  # Plan-time checks see only the alias names and the count. They cannot see whether an alias moved. The move is
  # blocked by ignore_changes on function_version, which the next assert checks in main.tf.
  assert {
    condition     = length(aws_lambda_alias.document_hub) == 2 && alltrue([for a in aws_lambda_alias.document_hub : contains(["web", "mcp"], a.name)])
    error_message = "The alias set must be exactly web and mcp (names and count only; alias movement is not visible in a plan-time test)."
  }
  assert {
    condition     = length(aws_lambda_alias.document_hub) == 2 && strcontains(file("main.tf"), "ignore_changes = [function_version]")
    error_message = "main.tf alias block must keep ignore_changes = [function_version]. Without it a plan would move web and mcp back to the variable or newest version."
  }
}
