output "function_name" {
  value = aws_lambda_function.erase.function_name
}

output "function_arn" {
  value = aws_lambda_function.erase.arn
}

output "role_arn" {
  value = aws_iam_role.erase.arn
}

output "schedule_name" {
  value = one(aws_scheduler_schedule.daily[*].name)
}

output "alarm_names" {
  value = sort([for alarm in aws_cloudwatch_metric_alarm.erase : alarm.alarm_name])
}

# What the plan will create, read back from the resources. Read by tests and by reviewers.
output "summary" {
  value = {
    function_name        = aws_lambda_function.erase.function_name
    runtime              = aws_lambda_function.erase.runtime
    handler              = aws_lambda_function.erase.handler
    memory_mb            = aws_lambda_function.erase.memory_size
    timeout_seconds      = aws_lambda_function.erase.timeout
    reserved_concurrency = aws_lambda_function.erase.reserved_concurrent_executions
    publish              = aws_lambda_function.erase.publish
    environment          = aws_lambda_function.erase.environment[0].variables
    package = {
      bucket         = aws_lambda_function.erase.s3_bucket
      key            = aws_lambda_function.erase.s3_key
      object_version = aws_lambda_function.erase.s3_object_version
      source_hash    = aws_lambda_function.erase.source_code_hash
    }
    retry_attempts      = aws_lambda_function_event_invoke_config.erase.maximum_retry_attempts
    role_boundary       = aws_iam_role.erase.permissions_boundary
    scheduler_boundary  = one(aws_iam_role.scheduler[*].permissions_boundary)
    log_group           = aws_cloudwatch_log_group.erase.name
    log_retention_days  = aws_cloudwatch_log_group.erase.retention_in_days
    schedule_name       = one(aws_scheduler_schedule.daily[*].name)
    schedule_expression = one(aws_scheduler_schedule.daily[*].schedule_expression)
    schedule_timezone   = one(aws_scheduler_schedule.daily[*].schedule_expression_timezone)
    schedule_flex_mode  = one(aws_scheduler_schedule.daily[*].flexible_time_window[0].mode)
    schedule_retry      = one(aws_scheduler_schedule.daily[*].target[0].retry_policy[0].maximum_retry_attempts)
    schedule_target     = one(aws_scheduler_schedule.daily[*].target[0].arn)
    alarms = { for key, alarm in aws_cloudwatch_metric_alarm.erase : key => {
      name               = alarm.alarm_name
      namespace          = alarm.namespace
      metric             = alarm.metric_name
      statistic          = alarm.statistic
      period             = alarm.period
      evaluation_periods = alarm.evaluation_periods
      operator           = alarm.comparison_operator
      threshold          = alarm.threshold
      missing            = alarm.treat_missing_data
      dimensions         = alarm.dimensions
      actions            = alarm.alarm_actions
    } }
    timeout_seconds  = var.timeout_seconds
    erase_policy     = aws_iam_role_policy.erase.policy
    logs_policy      = aws_iam_role_policy.logs.policy
    scheduler_policy = one(aws_iam_role_policy.scheduler_invoke[*].policy)
  }
}
