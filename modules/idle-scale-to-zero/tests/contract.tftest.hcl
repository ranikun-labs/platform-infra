mock_provider "aws" {}

variables {
  name_prefix            = "test-dev"
  cluster_arn            = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  gateway_log_group_name = "/ecs/test-dev-gateway"
  services = {
    gateway = "test-dev-gateway"
    core    = "test-dev-core"
    carelog = "ranikun-carelog-dev-api"
    finance = "ranikun-finance-dev-api"
  }
}

run "disabled_by_default_creates_nothing" {
  command = plan

  variables {
    enabled                = false
    services               = {}
    gateway_log_group_name = null
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.idle) == 0 && length(aws_cloudwatch_log_metric_filter.gateway_access) == 0
    error_message = "Default (disabled) must create no alarm or metric filter."
  }
  assert {
    condition     = length(aws_appautoscaling_target.service) == 0 && length(aws_appautoscaling_policy.scale_to_zero) == 0
    error_message = "Default (disabled) must create no scalable target or policy."
  }
}

run "enabled_alarm_is_five_one_minute_periods_at_zero" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].evaluation_periods == 5 && aws_cloudwatch_metric_alarm.idle[0].period == 60
    error_message = "Alarm must evaluate 5 periods of 60 seconds (5 minutes idle)."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].threshold == 0 && aws_cloudwatch_metric_alarm.idle[0].comparison_operator == "LessThanOrEqualToThreshold"
    error_message = "Alarm must fire when the request count is <= 0."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].treat_missing_data == "breaching" && aws_cloudwatch_metric_alarm.idle[0].statistic == "Sum"
    error_message = "Missing data must be breaching and the statistic must be Sum."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].metric_name == aws_cloudwatch_log_metric_filter.gateway_access[0].metric_transformation[0].name && aws_cloudwatch_metric_alarm.idle[0].namespace == aws_cloudwatch_log_metric_filter.gateway_access[0].metric_transformation[0].namespace
    error_message = "Alarm must read the metric the filter writes."
  }
}

run "policies_only_set_capacity_to_zero" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = alltrue([for k, p in aws_appautoscaling_policy.scale_to_zero : p.step_scaling_policy_configuration[0].adjustment_type == "ExactCapacity"])
    error_message = "Every policy must use ExactCapacity."
  }
  assert {
    condition     = alltrue([for k, p in aws_appautoscaling_policy.scale_to_zero : alltrue([for a in p.step_scaling_policy_configuration[0].step_adjustment : a.scaling_adjustment == 0])])
    error_message = "Every policy must set capacity to 0 (never scale up)."
  }
  assert {
    condition     = alltrue([for k, t in aws_appautoscaling_target.service : t.min_capacity == 0 && t.max_capacity == 1 && t.scalable_dimension == "ecs:service:DesiredCount" && t.service_namespace == "ecs"])
    error_message = "Targets must be ECS DesiredCount with min 0 and max 1."
  }
  assert {
    condition     = length(aws_appautoscaling_target.service) == 4 && length(aws_appautoscaling_policy.scale_to_zero) == 4
    error_message = "Gateway, Core, Carelog and Finance must each get a target and policy."
  }
  assert {
    condition     = output.scalable_resource_ids == ["service/test-dev/ranikun-carelog-dev-api", "service/test-dev/test-dev-core", "service/test-dev/ranikun-finance-dev-api", "service/test-dev/test-dev-gateway"]
    error_message = "Resource IDs must be service/<cluster>/<service> for every service."
  }
}

run "filter_excludes_health_and_actuator_paths" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = strcontains(aws_cloudwatch_log_metric_filter.gateway_access[0].pattern, "-\"/actuator/\"")
    error_message = "Metric filter must exclude /actuator/ (container health checks and scrapes are not traffic)."
  }
  assert {
    condition     = strcontains(aws_cloudwatch_log_metric_filter.gateway_access[0].pattern, "\"reactor.netty.http.server.AccessLog\"")
    error_message = "Metric filter must match the Reactor Netty access-log logger only."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_access[0].log_group_name == "/ecs/test-dev-gateway"
    error_message = "Metric filter must read the Gateway log group."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_access[0].metric_transformation[0].value == "1"
    error_message = "Each matching access-log line must count as one request."
  }
}

run "rejects_aws_reserved_namespace" {
  command = plan

  variables {
    enabled          = true
    metric_namespace = "AWS/ECS"
  }

  expect_failures = [var.metric_namespace]
}

run "rejects_enabled_without_log_group" {
  command = plan

  variables {
    enabled                = true
    gateway_log_group_name = null
  }

  expect_failures = [var.enabled]
}
