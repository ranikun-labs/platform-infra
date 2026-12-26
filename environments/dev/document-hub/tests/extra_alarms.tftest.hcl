# RPL-633 extra alarms of the document hub. Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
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
}

run "extra_alarms_off_by_default" {
  command = plan

  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.extra_table) == 0 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 0
    error_message = "With the extra switch off the plan must add no alarm."
  }
}

run "extra_alarms_on" {
  command = plan

  variables {
    document_hub_enabled              = true
    document_hub_function_enabled     = true
    document_hub_extra_alarms_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.extra_table) == 2 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 1
    error_message = "The extra switch must add two table alarms and one function duration alarm."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.extra_function_duration[0].threshold == 23200 && aws_cloudwatch_metric_alarm.extra_function_duration[0].extended_statistic == "p95"
    error_message = "Duration must be p95 at 80% of the 29 second timeout (23200 ms)."
  }
  assert {
    condition     = alltrue([for a in aws_cloudwatch_metric_alarm.extra_table : startswith(a.alarm_name, "dev-devai-document-hub-")])
    error_message = "Extra alarm names must keep the dev-devai-document-hub- prefix."
  }
}

run "extra_alarms_without_hub_create_nothing" {
  command = plan

  variables {
    document_hub_extra_alarms_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.extra_table) == 0 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 0
    error_message = "Without the hub switches the extra alarms must not exist."
  }
}
