locals {
  # Parsed only when enabled, so a disabled caller never fails on the ARN shape.
  cluster_name = var.enabled ? regex("cluster/([^/]+)$", var.cluster_arn)[0] : null

  # Reactor Netty access log (reactor-netty-http 1.2.5, BaseAccessLogHandler): logger
  # `reactor.netty.http.server.AccessLog`, line `<ip> - - [date] "METHOD /path HTTP/1.1" ...`.
  # The quoted logger name is kept by Spring Boot's default console pattern (%logger{39}; this app has no logback override).
  # `-"/actuator/"` drops container health probes (localhost:9091 /actuator/health/*) and the
  # /actuator/prometheus scrape, so probes never count as traffic.
  access_log_pattern = "\"reactor.netty.http.server.AccessLog\" -\"/actuator/\""

  # Guard: the same access-log logger restricted to /actuator/ paths (container health probe on 9091, ALB probe if
  # enabled, prometheus scrape). The health probe is a fixed-interval request, so it writes lines even with zero traffic.
  # A stopped access log writes none of these lines, so the guard goes missing and the alarm cannot fire.
  health_probe_pattern = "\"reactor.netty.http.server.AccessLog\" \"/actuator/\""

  services           = var.enabled ? var.services : {}
  metric_name        = "GatewayAccessRequests"
  health_metric_name = "GatewayHealthProbeLines"

  # Gateway-absent path (opt-in). The access-log signal above is silent while the Gateway is stopped, so a product
  # service started alone never reaches ALARM (RPL-201). ECS publishes AWS/ECS CPUUtilization per service only while
  # that service has running tasks, so SampleCount > 0 means "has running tasks". No extra resource, no Container Insights.
  gateway_signal_enabled = var.enabled && var.gateway_absent_scale_to_zero
  product_service_keys   = [for k in sort(keys(local.services)) : k if k != var.gateway_service_key]
  gateway_absent_queries = local.gateway_signal_enabled ? merge(
    { gw_samples = local.services[var.gateway_service_key] },
    { for i, k in local.product_service_keys : "product_${i}" => local.services[k] },
  ) : {}
  product_samples_sum = length(local.product_service_keys) > 0 ? join(" + ", [for i, _ in local.product_service_keys : "FILL(product_${i}, 0)"]) : "0"

  # Idle = (Gateway has no tasks and no probe lines AND a product has tasks) OR (access log writes probes and no requests).
  # The second clause is the original rule with FILL, so a silent access log is still never idle.
  idle_expression_base           = "IF(health_probes > 0 AND FILL(requests, 0) == 0, 1, 0)"
  idle_expression_gateway_absent = "IF(((FILL(gw_samples, 0) + FILL(health_probes, 0)) == 0 AND (${local.product_samples_sum}) > 0) OR (FILL(health_probes, 0) > 0 AND FILL(requests, 0) == 0), 1, 0)"
  idle_expression                = local.gateway_signal_enabled ? local.idle_expression_gateway_absent : local.idle_expression_base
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

# Guard signal: access-log lines for /actuator/ probes. Non-zero only while the Reactor Netty access log itself is
# writing, so it proves access logging works. A generic Gateway log line (app or tunnel) cannot satisfy it.
# Renamed from gateway_lines (which counted every line). `moved` keeps the resource address mapping, and the AWS filter
# name stays `gateway-log-lines`: the provider marks `name` as ForceNew (6.24.0, logs/metric_filter.go), so renaming it
# would replace the filter. Only `pattern` and `metric_transformation` change in place.
moved {
  from = aws_cloudwatch_log_metric_filter.gateway_lines
  to   = aws_cloudwatch_log_metric_filter.gateway_health
}

resource "aws_cloudwatch_log_metric_filter" "gateway_health" {
  count          = var.enabled ? 1 : 0
  name           = "${var.name_prefix}-gateway-log-lines"
  log_group_name = var.gateway_log_group_name
  pattern        = local.health_probe_pattern

  metric_transformation {
    name      = local.health_metric_name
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
# One step from 0 to +infinity: AWS rejects a step_adjustment with neither bound (ValidationException), so the lower bound
# 0 is required. The alarm is GreaterThanThreshold with threshold 0 and idle is 1, so every breach falls in this step.
# The alarm's own threshold alone decides when to act.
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
      scaling_adjustment          = 0
      metric_interval_lower_bound = 0
    }
  }
}

# Scale-in fires only when the observation is healthy AND idle:
#   - health_probes: /actuator/ access-log lines per minute (guard). Written only by the access log, so no datapoint
#     means the access log is not writing (stopped, broken or silent). That is not idle.
#   - requests: non-health access-log requests per minute. No datapoint means zero requests, so FILL(requests, 0).
#   - idle = 1 only when health_probes > 0 and requests == 0. Any other combination (including missing probes) is not idle.
# treat_missing_data = notBreaching: a silent or broken log stream never reaches ALARM, so it never scales to 0.
# idle_evaluation_minutes consecutive 60-second periods of idle are required before ALARM (all of them must breach).
# Requires a Gateway container health check that sends an HTTP request to the management port (/actuator/...).
resource "aws_cloudwatch_metric_alarm" "idle" {
  count      = var.enabled ? 1 : 0
  alarm_name = "${var.name_prefix}-idle-scale-to-zero"
  alarm_description = join("", [
    "Gateway access log is writing probe lines but no non-health requests for ${var.idle_evaluation_minutes} minutes. Sets DEV services to 0 tasks. Never scales up.",
    # Only when opted in, so the default description (and plan) stay unchanged.
    local.gateway_signal_enabled ? " Also idle when the Gateway has no running tasks and a product service still runs for ${var.idle_evaluation_minutes} minutes." : "",
  ])
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  # Period below is 60 seconds, so one evaluation period is one minute. Datapoints equal periods: every period must breach.
  evaluation_periods  = var.idle_evaluation_minutes
  datapoints_to_alarm = var.idle_evaluation_minutes
  treat_missing_data  = "notBreaching"
  # Hold switch: false keeps the alarm evaluating but stops it from running the scale-to-zero policies (for ECS deploys and manual wake-ups).
  actions_enabled = var.alarm_actions_enabled
  alarm_actions   = [for k in keys(aws_appautoscaling_policy.scale_to_zero) : aws_appautoscaling_policy.scale_to_zero[k].arn]
  tags            = var.tags

  metric_query {
    id          = "requests"
    return_data = false
    metric {
      metric_name = local.metric_name
      namespace   = var.metric_namespace
      period      = 60
      stat        = "Sum"
    }
  }

  metric_query {
    id          = "health_probes"
    return_data = false
    metric {
      metric_name = local.health_metric_name
      namespace   = var.metric_namespace
      period      = 60
      stat        = "Sum"
    }
  }

  # Opt-in only: one AWS/ECS SampleCount query per service that has running tasks (Gateway first, then products).
  dynamic "metric_query" {
    for_each = local.gateway_absent_queries
    content {
      id          = metric_query.key
      return_data = false
      metric {
        metric_name = "CPUUtilization"
        namespace   = "AWS/ECS"
        period      = 60
        stat        = "SampleCount"
        dimensions = {
          ClusterName = local.cluster_name
          ServiceName = metric_query.value
        }
      }
    }
  }

  metric_query {
    id          = "idle"
    expression  = local.idle_expression
    label       = "Gateway idle: access log writing, no non-health requests"
    return_data = true
  }
}
