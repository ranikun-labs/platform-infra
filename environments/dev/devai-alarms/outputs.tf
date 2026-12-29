output "alert_topic_arn" {
  description = "Topic to subscribe to by hand. Null while the switch is off."
  value       = one(aws_sns_topic.alerts[*].arn)
}

output "alarm_names" {
  description = "Every CloudWatch alarm this root manages."
  value = sort(concat(
    [for a in aws_cloudwatch_metric_alarm.lambda : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.lambda_p99 : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.api : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.ses : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.db_idle_connections : a.alarm_name],
  ))
}
