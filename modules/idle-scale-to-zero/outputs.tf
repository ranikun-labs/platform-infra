output "enabled" {
  value = var.enabled
}

output "alarm_name" {
  value = var.enabled ? aws_cloudwatch_metric_alarm.idle[0].alarm_name : null
}

output "alarm_evaluation_periods" {
  description = "Consecutive 1-minute periods required before the alarm fires. Default 5; DEV sets 10."
  value       = var.enabled ? aws_cloudwatch_metric_alarm.idle[0].evaluation_periods : null
}

output "alarm_actions_enabled" {
  value = var.enabled ? aws_cloudwatch_metric_alarm.idle[0].actions_enabled : null
}

output "scalable_resource_ids" {
  description = "Application Auto Scaling resource IDs (service/<cluster>/<service>) under the scale-to-zero policy."
  value       = [for k in sort(keys(aws_appautoscaling_target.service)) : aws_appautoscaling_target.service[k].resource_id]
}

output "scale_to_zero_policy_arns" {
  value = [for k in sort(keys(aws_appautoscaling_policy.scale_to_zero)) : aws_appautoscaling_policy.scale_to_zero[k].arn]
}

output "gateway_absent_alarm_name" {
  description = "Name of the opt-in Gateway-absent alarm, or null when the opt-in is off (no alarm is created)."
  value       = local.gateway_absent_enabled ? aws_cloudwatch_metric_alarm.gateway_absent[0].alarm_name : null
}
