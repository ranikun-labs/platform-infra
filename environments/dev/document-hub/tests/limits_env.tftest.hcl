# RPL-633 hub limits and write switch. The plan refuses a missing, malformed or inconsistent value before any apply.
# Mock provider, plan only. No AWS call. The approved values are written once below; each run changes only what it tests.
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

# ---- Accepted

run "approved_values_pass" {
  command = plan

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1
    error_message = "The approved values must pass the plan."
  }
}

run "lower_values_pass" {
  command = plan

  variables {
    environment = {
      PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES     = "1"
      PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES        = "1"
      PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS         = "1"
      PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES     = "1"
      PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE      = "1"
      PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = "1"
      PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY    = "1"
      PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = "1"
      PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY    = "1"
      PLATFORM_DOCUMENT_HUB_WRITES                = "enabled"
    }
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1
    error_message = "Values at the lower bound of 1 must pass."
  }
}

run "paused_passes" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = "paused" })
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1
    error_message = "paused must pass: writes are refused by the server, reads stay."
  }
}

run "off_accepts_empty_map" {
  command = plan

  variables {
    document_hub_enabled = false
    environment          = {}
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 0
    error_message = "With the hub off, an empty environment must pass and create nothing."
  }
}

# ---- Missing names (the 9 limits and the write switch). Each run drops exactly one.

run "missing_max_storage_bytes" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES" }
  }

  expect_failures = [var.environment]
}

run "missing_max_categories" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES" }
  }

  expect_failures = [var.environment]
}

run "missing_max_documents" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS" }
  }

  expect_failures = [var.environment]
}

run "missing_max_content_bytes" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES" }
  }

  expect_failures = [var.environment]
}

run "missing_reads_per_minute" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE" }
  }

  expect_failures = [var.environment]
}

run "missing_web_writes_per_minute" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE" }
  }

  expect_failures = [var.environment]
}

run "missing_web_writes_per_day" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY" }
  }

  expect_failures = [var.environment]
}

run "missing_ai_creates_per_minute" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE" }
  }

  expect_failures = [var.environment]
}

run "missing_ai_creates_per_day" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY" }
  }

  expect_failures = [var.environment]
}

run "missing_writes" {
  command = plan

  variables {
    environment = { for k, v in var.environment : k => v if k != "PLATFORM_DOCUMENT_HUB_WRITES" }
  }

  expect_failures = [var.environment]
}

# ---- Format: zero, negative, leading zero, space, decimal, non-number, digits beyond the integer limit

run "zero_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES = "0" })
  }

  expect_failures = [var.environment]
}

run "negative_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE = "-1" })
  }

  expect_failures = [var.environment]
}

run "leading_zero_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS = "020" })
  }

  expect_failures = [var.environment]
}

run "space_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = " 20" })
  }

  expect_failures = [var.environment]
}

run "decimal_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES = "1024.5" })
  }

  expect_failures = [var.environment]
}

run "text_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = "ten" })
  }

  expect_failures = [var.environment]
}

run "huge_digits_rejected_without_error" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES = "99999999999999999999999999999999" })
  }

  expect_failures = [var.environment]
}

# ---- Above the approved ceiling (one run per number)

run "over_max_storage_bytes" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES = "10485761" })
  }

  expect_failures = [var.environment]
}

run "over_max_categories" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES = "31" })
  }

  expect_failures = [var.environment]
}

run "over_max_documents" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS = "201" })
  }

  expect_failures = [var.environment]
}

run "over_max_content_bytes" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES = "102401" })
  }

  expect_failures = [var.environment]
}

run "over_reads_per_minute" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE = "61" })
  }

  expect_failures = [var.environment]
}

run "over_web_writes_per_minute" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = "21" })
  }

  expect_failures = [var.environment]
}

run "over_web_writes_per_day" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY = "501" })
  }

  expect_failures = [var.environment]
}

run "over_ai_creates_per_minute" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = "11" })
  }

  expect_failures = [var.environment]
}

run "over_ai_creates_per_day" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY = "101" })
  }

  expect_failures = [var.environment]
}

# ---- Relations between values

run "web_day_below_minute_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY = "19" })
  }

  expect_failures = [var.environment]
}

run "ai_day_below_minute_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY = "9" })
  }

  expect_failures = [var.environment]
}

run "content_above_storage_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, {
      PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES = "1024"
      PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES = "2048"
    })
  }

  expect_failures = [var.environment]
}

# ---- Write switch: exactly enabled or paused

run "writes_capitalized_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = "Enabled" })
  }

  expect_failures = [var.environment]
}

run "writes_empty_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = "" })
  }

  expect_failures = [var.environment]
}

run "writes_typo_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = "pausd" })
  }

  expect_failures = [var.environment]
}

run "writes_space_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = "paused " })
  }

  expect_failures = [var.environment]
}

run "writes_null_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_WRITES = null })
  }

  expect_failures = [var.environment]
}

run "numeric_null_rejected" {
  command = plan

  variables {
    environment = merge(var.environment, { PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE = null })
  }

  expect_failures = [var.environment]
}
