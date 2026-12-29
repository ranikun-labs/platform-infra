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
    condition     = length(aws_cloudwatch_log_metric_filter.gateway_health) == 0
    error_message = "Default (disabled) must create no health-probe guard filter."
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
    condition     = aws_cloudwatch_metric_alarm.idle[0].evaluation_periods == 5 && aws_cloudwatch_metric_alarm.idle[0].datapoints_to_alarm == 5
    error_message = "Alarm must require 5 of 5 one-minute periods (5 minutes idle)."
  }
  assert {
    condition     = strcontains(aws_cloudwatch_metric_alarm.idle[0].alarm_description, "for 5 minutes")
    error_message = "Default alarm description must state 5 minutes so the default is unchanged."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].threshold == 0 && aws_cloudwatch_metric_alarm.idle[0].comparison_operator == "GreaterThanThreshold"
    error_message = "Alarm must fire only when the idle expression is above 0 (idle = 1)."
  }
  assert {
    condition     = alltrue([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].period == 60 && q.metric[0].stat == "Sum" if q.id != "idle"])
    error_message = "Every metric query must use 60-second periods and the Sum statistic."
  }
}

run "idle_evaluation_minutes_ten_sets_periods_and_description" {
  command = plan

  variables {
    enabled                 = true
    idle_evaluation_minutes = 10
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].evaluation_periods == 10 && aws_cloudwatch_metric_alarm.idle[0].datapoints_to_alarm == 10
    error_message = "idle_evaluation_minutes = 10 must require 10 of 10 one-minute periods."
  }
  assert {
    condition     = strcontains(aws_cloudwatch_metric_alarm.idle[0].alarm_description, "for 10 minutes") && !strcontains(aws_cloudwatch_metric_alarm.idle[0].alarm_description, "for 5 minutes")
    error_message = "Alarm description must follow idle_evaluation_minutes and must not keep the 5-minute text."
  }
}

run "rejects_idle_evaluation_minutes_zero" {
  command = plan

  variables {
    enabled                 = true
    idle_evaluation_minutes = 0
  }

  expect_failures = [var.idle_evaluation_minutes]
}

run "rejects_idle_evaluation_minutes_above_sixty" {
  command = plan

  variables {
    enabled                 = true
    idle_evaluation_minutes = 61
  }

  expect_failures = [var.idle_evaluation_minutes]
}

run "rejects_idle_evaluation_minutes_fractional" {
  command = plan

  variables {
    enabled                 = true
    idle_evaluation_minutes = 2.5
  }

  expect_failures = [var.idle_evaluation_minutes]
}

run "missing_data_never_counts_as_idle" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].treat_missing_data == "notBreaching"
    error_message = "Missing data must be notBreaching. A silent or broken log stream must never scale services to 0."
  }
  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]) == "IF(health_probes > 0 AND FILL(requests, 0) == 0, 1, 0)"
    error_message = "Idle expression must require access-log probe lines > 0 and zero requests, with missing requests filled as 0 and missing probe lines left missing."
  }
  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.return_data if q.id == "idle"]) == true && alltrue([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.return_data == false if q.id != "idle"])
    error_message = "Only the idle expression may return data to the alarm."
  }
}

run "alarm_reads_request_and_guard_metrics_the_filters_write" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].metric_name if q.id == "requests"]) == aws_cloudwatch_log_metric_filter.gateway_access[0].metric_transformation[0].name
    error_message = "requests query must read the access-request metric the access filter writes."
  }
  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].metric_name if q.id == "health_probes"]) == aws_cloudwatch_log_metric_filter.gateway_health[0].metric_transformation[0].name
    error_message = "health_probes query must read the probe-line metric the guard filter writes."
  }
  assert {
    condition     = alltrue([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].namespace == "RanikunDev/IdleScaleToZero" if q.id != "idle"])
    error_message = "Both metric queries must read the module's namespace."
  }
}

run "alarm_actions_default_on_and_can_be_held" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].actions_enabled == true && output.alarm_actions_enabled == true
    error_message = "Alarm actions must be enabled by default."
  }
}

run "alarm_hold_disables_actions_but_keeps_alarm" {
  command = plan

  variables {
    enabled               = true
    alarm_actions_enabled = false
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].actions_enabled == false && output.alarm_actions_enabled == false
    error_message = "alarm_actions_enabled = false must hold the policies while the alarm keeps being created."
  }
  assert {
    condition     = output.alarm_name == "test-dev-idle-scale-to-zero"
    error_message = "Holding the alarm must not remove or rename it."
  }
}

run "health_probe_guard_matches_only_access_log_probe_lines" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_health[0].pattern == "\"reactor.netty.http.server.AccessLog\" \"/actuator/\"" && aws_cloudwatch_log_metric_filter.gateway_health[0].log_group_name == "/ecs/test-dev-gateway"
    error_message = "Guard filter must match the Reactor Netty access-log logger AND /actuator/ in the Gateway log group. Generic app or tunnel lines must not match."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_health[0].metric_transformation[0].name == "GatewayHealthProbeLines" && aws_cloudwatch_log_metric_filter.gateway_health[0].metric_transformation[0].value == "1"
    error_message = "Guard filter must count one per probe line into GatewayHealthProbeLines."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_health[0].name == "test-dev-gateway-log-lines"
    error_message = "Guard filter name must stay the original gateway-log-lines. name is ForceNew, so renaming it replaces the applied filter in the moved block."
  }
}

run "access_log_stopped_cannot_trigger_idle" {
  # Metric math is not evaluated by plan. These assertions pin the inputs: with the access log stopped, neither the
  # probe-line guard nor the request metric gets datapoints, and the idle expression needs the guard to be > 0.
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = !contains([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].metric_name if length(q.metric) > 0], "GatewayLogLines")
    error_message = "No metric query may read the old all-lines metric. Generic log lines must never prove the access log is alive."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.gateway_health[0].log_group_name == aws_cloudwatch_log_metric_filter.gateway_access[0].log_group_name
    error_message = "Guard and request filters must read the same Gateway log group, so a stopped access log silences both."
  }
  assert {
    condition     = strcontains(one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]), "IF(health_probes > 0 AND") && aws_cloudwatch_metric_alarm.idle[0].treat_missing_data == "notBreaching"
    error_message = "Idle must require probe lines > 0 (a missing guard is not idle) and missing data must be notBreaching."
  }
}

run "policy_step_has_lower_bound_so_aws_accepts_it" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = alltrue([for k, p in aws_appautoscaling_policy.scale_to_zero : alltrue([for a in p.step_scaling_policy_configuration[0].step_adjustment : a.metric_interval_lower_bound == "0"])])
    error_message = "Every step_adjustment must set metric_interval_lower_bound = 0. AWS rejects a step with neither bound, so an unbounded step must never come back."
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

run "gateway_absent_off_keeps_plan_unchanged" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = length([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q if q.id != "idle"]) == 2
    error_message = "Default (opt-in off) must add no gateway or product sample queries; only requests and health_probes remain."
  }
  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]) == "IF(health_probes > 0 AND FILL(requests, 0) == 0, 1, 0)"
    error_message = "Default idle expression must stay byte-identical to the original rule."
  }
  assert {
    condition     = !strcontains(aws_cloudwatch_metric_alarm.idle[0].alarm_description, "Also idle")
    error_message = "Default alarm description must not change when the opt-in is off."
  }
}

run "gateway_absent_on_adds_sample_queries_for_every_service" {
  command = plan

  variables {
    enabled                      = true
    gateway_absent_scale_to_zero = true
  }

  assert {
    condition     = length([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q if startswith(q.id, "product_")]) == 3
    error_message = "Opt-in must read sample counts for Core, Carelog and Finance (every service except the Gateway)."
  }
  assert {
    condition     = one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].dimensions["ServiceName"] if q.id == "gw_samples"]) == "test-dev-gateway"
    error_message = "gw_samples must read the Gateway service only."
  }
  assert {
    condition     = alltrue([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.metric[0].namespace == "AWS/ECS" && q.metric[0].metric_name == "CPUUtilization" && q.metric[0].stat == "SampleCount" && q.metric[0].dimensions["ClusterName"] == "test-dev" if startswith(q.id, "product_") || q.id == "gw_samples"])
    error_message = "Sample queries must read AWS/ECS CPUUtilization SampleCount for the cluster, which exists only while a service has running tasks."
  }
  assert {
    condition     = alltrue([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.return_data == false if q.id != "idle"]) && one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.return_data if q.id == "idle"]) == true
    error_message = "Only the idle expression may return data to the alarm."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].treat_missing_data == "notBreaching" && aws_cloudwatch_metric_alarm.idle[0].evaluation_periods == 5 && aws_cloudwatch_metric_alarm.idle[0].datapoints_to_alarm == 5
    error_message = "Opt-in must keep notBreaching and the same consecutive-period requirement: a just-started product gets the full window."
  }
}

run "gateway_absent_expression_keeps_gateway_path_and_requires_no_gateway_tasks" {
  command = plan

  variables {
    enabled                      = true
    gateway_absent_scale_to_zero = true
  }

  assert {
    condition     = strcontains(one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]), "(FILL(gw_samples, 0) + FILL(health_probes, 0)) == 0") && strcontains(one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]), "FILL(health_probes, 0) > 0 AND FILL(requests, 0) == 0")
    error_message = "Gateway-absent idle needs no Gateway tasks and no probe lines. The original access-log rule must stay as the other branch, so a running Gateway behaves as before."
  }
  assert {
    condition     = strcontains(one([for q in aws_cloudwatch_metric_alarm.idle[0].metric_query : q.expression if q.id == "idle"]), "(FILL(product_0, 0) + FILL(product_1, 0) + FILL(product_2, 0)) > 0")
    error_message = "Gateway-absent idle must require at least one product service with running tasks."
  }
  assert {
    condition     = strcontains(aws_cloudwatch_metric_alarm.idle[0].alarm_description, "Also idle when the Gateway has no running tasks")
    error_message = "Opt-in description must say the Gateway-absent path exists and follow idle_evaluation_minutes."
  }
}

run "gateway_absent_hold_still_pauses_actions" {
  command = plan

  variables {
    enabled                      = true
    gateway_absent_scale_to_zero = true
    alarm_actions_enabled        = false
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.idle[0].actions_enabled == false
    error_message = "The hold switch must still stop both paths (deploys must not be scaled to 0 by the new path)."
  }
}

run "gateway_absent_flag_without_enable_creates_nothing" {
  command = plan

  variables {
    enabled                      = false
    services                     = {}
    gateway_log_group_name       = null
    gateway_absent_scale_to_zero = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.idle) == 0 && length(aws_appautoscaling_target.service) == 0
    error_message = "The opt-in flag alone must create nothing while the module is disabled."
  }
}
