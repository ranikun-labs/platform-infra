# Alarm names start with dev-devai- because the topic of environments/dev/devai-alarms accepts only alarms with that prefix.
locals {
  table_alarms = local.table_on == 1 ? {
    write-throttle        = { metric = "WriteThrottleEvents", threshold = 1, periods = 1 }
    read-throttle         = { metric = "ReadThrottleEvents", threshold = 1, periods = 1 }
    transaction-conflicts = { metric = "TransactionConflict", threshold = var.transaction_conflicts_threshold, periods = 1 }
    # Cost signal before the ceiling: average write use over 5 minutes, three times in a row.
    write-usage = { metric = "ConsumedWriteCapacityUnits", threshold = coalesce(var.max_write_request_units, 1) * 300 * var.write_usage_alarm_percent / 100, periods = 3 }
  } : {}

  # Function-wide, so a call that skips the aliases is counted too. An error the app answers itself (a 503) is not in Errors.
  function_alarms = local.function_on == 1 ? {
    errors    = { metric = "Errors", threshold = var.lambda_errors_threshold }
    throttles = { metric = "Throttles", threshold = 1 }
  } : {}
}

resource "aws_cloudwatch_metric_alarm" "table" {
  for_each = local.table_alarms

  alarm_name          = "dev-devai-document-hub-table-${each.key}"
  alarm_description   = "Document hub table ${each.value.metric}."
  namespace           = "AWS/DynamoDB"
  metric_name         = each.value.metric
  dimensions          = { TableName = local.name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching" # No traffic means no data.
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = local.tags
}

resource "aws_cloudwatch_metric_alarm" "function" {
  for_each = local.function_alarms

  alarm_name          = "dev-devai-document-hub-function-${each.key}"
  alarm_description   = "Document hub function ${each.value.metric}."
  namespace           = "AWS/Lambda"
  metric_name         = each.value.metric
  dimensions          = { FunctionName = local.name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching" # No traffic means no data.
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = local.tags
}

# A warning, not an error: the table may be created before the alarm topic exists.
check "alarms_reach_someone" {
  assert {
    condition     = !var.document_hub_enabled || length(var.alarm_topic_arns) > 0
    error_message = "alarm_topic_arns is empty, so the document hub alarms notify nobody."
  }
}

# ---- Extra alarms (RPL-633), OFF by default. Same topics, names and tags as above. Turn on with document_hub_extra_alarms_enabled.
# SystemErrors: DynamoDB-side failures (the 5xx-class errors the table reports). UserErrors: client-side request errors. The erasure
# tool's delete failures are not a metric of this table: they are counted in the tool's ledger, so this alarm is only a proxy (UNKNOWN).
locals {
  extra_table_alarms = var.document_hub_extra_alarms_enabled && local.table_on == 1 ? {
    system-errors = { metric = "SystemErrors", threshold = 1 }
    user-errors   = { metric = "UserErrors", threshold = var.user_errors_alarm_threshold }
  } : {}

  # Duration p95 against 80% of the function timeout, so it moves with the timeout instead of a second number.
  extra_function_duration_on = var.document_hub_extra_alarms_enabled && local.function_on == 1
}

resource "aws_cloudwatch_metric_alarm" "extra_table" {
  for_each = local.extra_table_alarms

  alarm_name          = "dev-devai-document-hub-table-${each.key}"
  alarm_description   = "Document hub table ${each.value.metric}."
  namespace           = "AWS/DynamoDB"
  metric_name         = each.value.metric
  dimensions          = { TableName = local.name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = local.tags
}

resource "aws_cloudwatch_metric_alarm" "extra_function_duration" {
  count = local.extra_function_duration_on ? 1 : 0

  alarm_name          = "dev-devai-document-hub-function-duration"
  alarm_description   = "Document hub function Duration p95 at or above 80% of the timeout."
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  dimensions          = { FunctionName = local.name }
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = var.lambda_timeout_seconds * 1000 * 0.8
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = local.tags
}
