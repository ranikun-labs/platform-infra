locals {
  # Parsed only when enabled, so a disabled caller never fails on the ARN shape.
  cluster_name = var.enabled ? regex("cluster/([^/]+)$", var.cluster_arn)[0] : null

  # Reactor Netty access log (reactor-netty-http 1.2.5, BaseAccessLogHandler): logger
  # `reactor.netty.http.server.AccessLog`, line `<ip> - - [date] "METHOD /path HTTP/1.1" ...`.
  # The quoted logger name is kept by Spring Boot's default console pattern (%logger{39}; this app has no logback override).
  # `-"/actuator/"` drops container health probes (localhost:9091 /actuator/health/*) and the
  # /actuator/prometheus scrape, so probes never count as traffic.
  access_log_pattern = "\"reactor.netty.http.server.AccessLog\" -\"/actuator/\""

  services    = var.enabled ? var.services : {}
  metric_name = "GatewayAccessRequests"
}

resource "aws_cloudwatch_log_metric_filter" "gateway_access" {
  count          = var.enabled ? 1 : 0
  name           = "${var.name_prefix}-gateway-access-requests"
  log_group_name = var.gateway_log_group_name
  pattern        = local.access_log_pattern

  metric_transformation {
    name      = local.metric_name
    namespace = var.metric_namespace
    value     = "1"
    unit      = "Count"
  }
}

# Application Auto Scaling target. min 0 lets the policy reach zero; max 1 keeps the scalable range
# to the DEV single-task shape. Only the policy below ever writes desired count.
resource "aws_appautoscaling_target" "service" {
  for_each           = local.services
  service_namespace  = "ecs"
  scalable_dimension = "ecs:service:DesiredCount"
  resource_id        = "service/${local.cluster_name}/${each.value}"
  min_capacity       = 0
  max_capacity       = 1
}

# ExactCapacity 0 is the only action. The policy cannot scale up; the alarm can only ever set desired count to 0.
# A single unbounded step matches any alarm metric value, so the alarm's own threshold alone decides when to act.
resource "aws_appautoscaling_policy" "scale_to_zero" {
  for_each           = local.services
  name               = "${var.name_prefix}-${each.key}-idle-scale-to-zero"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.service[each.key].service_namespace
  scalable_dimension = aws_appautoscaling_target.service[each.key].scalable_dimension
  resource_id        = aws_appautoscaling_target.service[each.key].resource_id

  step_scaling_policy_configuration {
    adjustment_type         = "ExactCapacity"
    cooldown                = 300
    metric_aggregation_type = "Maximum"

    step_adjustment {
      scaling_adjustment = 0
    }
  }
}

# Sum of access-log requests per minute. No datapoint (no traffic, or Gateway already at 0) counts as breaching,
# so the alarm stays in ALARM while idle and the policies keep the services at 0.
resource "aws_cloudwatch_metric_alarm" "idle" {
  count               = var.enabled ? 1 : 0
  alarm_name          = "${var.name_prefix}-idle-scale-to-zero"
  alarm_description   = "No Gateway access requests for 5 minutes. Sets DEV services to 0 tasks. Never scales up."
  namespace           = var.metric_namespace
  metric_name         = local.metric_name
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "LessThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [for k in keys(aws_appautoscaling_policy.scale_to_zero) : aws_appautoscaling_policy.scale_to_zero[k].arn]
  tags                = var.tags
}
