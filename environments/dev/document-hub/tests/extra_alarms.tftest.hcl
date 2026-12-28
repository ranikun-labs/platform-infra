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
    condition     = length(aws_cloudwatch_metric_alarm.extra_table_system_errors) == 0 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 0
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
    condition     = length(aws_cloudwatch_metric_alarm.extra_table_system_errors) == 1 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 1
    error_message = "The extra switch must add one table SystemErrors alarm and one function duration alarm."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.extra_function_duration[0].threshold == 23200 && aws_cloudwatch_metric_alarm.extra_function_duration[0].extended_statistic == "p95"
    error_message = "Duration must be p95 at 80% of the 29 second timeout (23200 ms)."
  }
  assert {
    condition     = startswith(aws_cloudwatch_metric_alarm.extra_table_system_errors[0].alarm_name, "dev-devai-document-hub-")
    error_message = "The extra alarm name must keep the dev-devai-document-hub- prefix."
  }
  assert {
    condition     = length([for q in aws_cloudwatch_metric_alarm.extra_table_system_errors[0].metric_query : q if length(q.metric) > 0]) == 6
    error_message = "The SystemErrors alarm must read exactly the six operations the hub calls."
  }
  assert {
    condition     = toset([for q in aws_cloudwatch_metric_alarm.extra_table_system_errors[0].metric_query : q.metric[0].dimensions["Operation"] if length(q.metric) > 0]) == toset(["BatchGetItem", "GetItem", "PutItem", "Query", "TransactWriteItems", "UpdateItem"])
    error_message = "Operation dimensions must be exactly the hub operation list."
  }
  assert {
    condition     = alltrue([for q in aws_cloudwatch_metric_alarm.extra_table_system_errors[0].metric_query : q.metric[0].dimensions["TableName"] == "dev-platform-document-hub" && q.metric[0].metric_name == "SystemErrors" && q.metric[0].namespace == "AWS/DynamoDB" if length(q.metric) > 0])
    error_message = "Every metric must be SystemErrors of the hub table, namespace AWS/DynamoDB."
  }
  assert {
    condition     = anytrue([for q in aws_cloudwatch_metric_alarm.extra_table_system_errors[0].metric_query : q.expression == "FILL(m0,0)+FILL(m1,0)+FILL(m2,0)+FILL(m3,0)+FILL(m4,0)+FILL(m5,0)" if q.expression != null])
    error_message = "The total must be the sum of FILL(mN,0) over m0...m5, so an empty operation counts as 0."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.extra_table_system_errors[0].evaluation_periods == 3 && aws_cloudwatch_metric_alarm.extra_table_system_errors[0].datapoints_to_alarm == 1
    error_message = "The SystemErrors alarm must use 3 evaluation periods with 1 datapoint to alarm."
  }
  assert {
    condition     = length([for q in aws_cloudwatch_metric_alarm.extra_table_system_errors[0].metric_query : q if q.return_data]) == 1
    error_message = "Exactly one query may return data: the total."
  }
}

run "extra_alarms_without_hub_create_nothing" {
  command = plan

  variables {
    document_hub_extra_alarms_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.extra_table_system_errors) == 0 && length(aws_cloudwatch_metric_alarm.extra_function_duration) == 0
    error_message = "Without the hub switches the extra alarms must not exist."
  }
}
