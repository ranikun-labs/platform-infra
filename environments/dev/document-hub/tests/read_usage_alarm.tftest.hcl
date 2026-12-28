# RPL-633: read-usage alarm on the table (sustained use near the read ceiling). Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  aws_account_id           = "111122223333"
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub"
  lambda_handler           = "example.Handler::handleRequest"
  lambda_s3_bucket         = "artifact-bucket"
  lambda_s3_key            = "document-hub/app.zip"
  lambda_source_code_hash  = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency     = 0
  alarm_topic_arns         = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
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

run "on_at_cap_300_is_80_percent_sum_over_five_minutes" {
  command = plan

  variables {
    document_hub_enabled     = true
    max_read_request_units   = 300
    max_write_request_units  = 500
    read_usage_alarm_percent = 80
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.table["read-usage"].threshold == 72000
    error_message = "Read-usage threshold must be 300 units x 300 seconds x 80% = 72000 (Sum over one 5-minute period)."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.table["read-usage"].metric_name == "ConsumedReadCapacityUnits" && aws_cloudwatch_metric_alarm.table["read-usage"].statistic == "Sum" && aws_cloudwatch_metric_alarm.table["read-usage"].period == 300
    error_message = "Read-usage must use Sum over 300-second periods of ConsumedReadCapacityUnits."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.table["read-usage"].evaluation_periods == 3 && aws_cloudwatch_metric_alarm.table["read-usage"].treat_missing_data == "notBreaching"
    error_message = "Read-usage needs 3 periods and must not breach on missing data (no reads means no data)."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.table["read-usage"].alarm_actions) == 1
    error_message = "Read-usage must notify the same alert topic as the other table alarms."
  }
}

run "fifty_percent_of_100_is_15000" {
  command = plan

  variables {
    document_hub_enabled     = true
    max_read_request_units   = 100
    max_write_request_units  = 500
    read_usage_alarm_percent = 50
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.table["read-usage"].threshold == 15000
    error_message = "100 units x 300 seconds x 50% must be 15000."
  }
}

run "hub_off_has_no_table_alarms" {
  command = plan

  variables {
    document_hub_enabled    = false
    max_read_request_units  = 300
    max_write_request_units = 500
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.table) == 0
    error_message = "With the hub off there must be no table alarm, including read-usage."
  }
}

run "zero_percent_is_refused" {
  command = plan

  variables {
    document_hub_enabled     = true
    max_read_request_units   = 300
    max_write_request_units  = 500
    read_usage_alarm_percent = 0
  }

  expect_failures = [var.read_usage_alarm_percent]
}
