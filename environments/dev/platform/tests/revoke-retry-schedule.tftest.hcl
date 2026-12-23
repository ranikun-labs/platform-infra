# RPL-448 M-20 second part (§17.2.c.1, T34, T35): scheduled revoke-retry drain of the OAuth function.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/mock" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  u10_lambda_roles_enabled        = { oauth = true }
}

run "schedule_default_off_plans_nothing" {
  command = plan

  assert {
    condition = (
      length(aws_scheduler_schedule.m20) == 0 && length(aws_scheduler_schedule_group.m20) == 0 &&
      length(aws_iam_role.m20_scheduler) == 0 && length(aws_iam_role_policy.m20_scheduler) == 0 &&
      length(aws_lambda_function_event_invoke_config.m20_oauth) == 0 && length(aws_cloudwatch_log_metric_filter.m20) == 0 &&
      length(aws_cloudwatch_metric_alarm.m20_stuck) == 0 && length(aws_cloudwatch_metric_alarm.m20_missed) == 0 && length(aws_cloudwatch_metric_alarm.m20_errors) == 0 && length(aws_cloudwatch_metric_alarm.m20_blocked) == 0 && output.m20_scheduler_policy_json == null
    )
    error_message = "Default must create nothing of the schedule and set no output."
  }
}

run "index_switch_alone_adds_no_schedule" {
  command = plan
  variables {
    m20_revoke_retry_enabled = true
  }
  assert {
    condition     = length(aws_scheduler_schedule.m20) == 0 && length(aws_cloudwatch_log_metric_filter.m20) == 0
    error_message = "The index switch must not create the schedule."
  }
}

run "schedule_is_created_paused" {
  command = plan
  variables {
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
  }

  assert {
    condition     = aws_scheduler_schedule.m20[0].state == "DISABLED" && aws_cloudwatch_metric_alarm.m20_missed[0].actions_enabled == false
    error_message = "Without the active switch the schedule must be paused and the missed-run alarm silent."
  }
  assert {
    condition     = aws_scheduler_schedule.m20[0].schedule_expression == "rate(15 minutes)" && aws_scheduler_schedule.m20[0].target[0].input == "{\"source\":\"aws.scheduler\",\"task\":\"revoke-retry-drain\"}"
    error_message = "The period and the event are fixed by the contract."
  }
  assert {
    condition     = aws_scheduler_schedule.m20[0].target[0].arn == "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth" && aws_scheduler_schedule.m20[0].target[0].retry_policy[0].maximum_retry_attempts == 0 && aws_scheduler_schedule.m20[0].target[0].retry_policy[0].maximum_event_age_in_seconds == 900
    error_message = "The target must be the OAuth function, with no hand-over retry."
  }
  assert {
    condition     = aws_lambda_function_event_invoke_config.m20_oauth[0].function_name == "dev-platform-oauth" && aws_lambda_function_event_invoke_config.m20_oauth[0].maximum_retry_attempts == 0
    error_message = "Lambda must not repeat a failed run (overlapping runs)."
  }
  assert {
    condition = jsondecode(output.m20_scheduler_policy_json).permissions == {
      Version = "2012-10-17"
      Statement = [{
        Sid      = "InvokeOauthFunctionOnly"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth"]
      }]
    } && aws_iam_role_policy.m20_scheduler[0].policy == jsonencode(jsondecode(output.m20_scheduler_policy_json).permissions)
    error_message = "The scheduler role may invoke the OAuth function and nothing else (T35)."
  }
  assert {
    condition = jsondecode(aws_iam_role.m20_scheduler[0].assume_role_policy).Statement[0].Principal.Service == ["scheduler.amazonaws.com"] && jsondecode(aws_iam_role.m20_scheduler[0].assume_role_policy).Statement[0].Condition.StringEquals == {
      "aws:SourceAccount" = "111122223333"
      "aws:SourceArn"     = "arn:aws:scheduler:ap-northeast-2:111122223333:schedule-group/${aws_scheduler_schedule_group.m20[0].name}"
    }
    error_message = "Only schedules of this group in this account may use the role."
  }
  assert {
    condition     = toset([for f in aws_cloudwatch_log_metric_filter.m20 : f.log_group_name]) == toset(["/aws/lambda/dev-platform-oauth"]) && length(aws_cloudwatch_log_metric_filter.m20) == 6
    error_message = "The six filters must read the OAuth function log group."
  }
  assert {
    condition     = aws_cloudwatch_log_metric_filter.m20["run"].pattern == "revoke_retry_run" && aws_cloudwatch_log_metric_filter.m20["stuck-log"].pattern == "revoke_retry_stuck" && aws_cloudwatch_log_metric_filter.m20["invalid-scope"].pattern == "revoke_retry_invalid_scope" && can(regex(trim(aws_cloudwatch_log_metric_filter.m20["stuck-run"].pattern, "%"), "\"deferred\":0,\"stuck\":2,")) && !can(regex(trim(aws_cloudwatch_log_metric_filter.m20["stuck-run"].pattern, "%"), "\"deferred\":3,\"stuck\":0,\"alarmFailed\":1"))
    error_message = "The stuck pattern must match stuck > 0 and must not match stuck = 0."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.m20_missed[0].treat_missing_data == "breaching" && aws_cloudwatch_metric_alarm.m20_missed[0].metric_name == "Runs" && aws_cloudwatch_metric_alarm.m20_stuck[0].metric_name == "NeedsAttention" && toset([for k, f in aws_cloudwatch_log_metric_filter.m20 : f.metric_transformation[0].name if contains(["stuck-log", "stuck-run", "invalid-scope"], k)]) == toset(["NeedsAttention"])
    error_message = "No run data must count as a missed run."
  }
  assert {
    condition     = alltrue([for a in [aws_cloudwatch_metric_alarm.m20_stuck[0], aws_cloudwatch_metric_alarm.m20_missed[0], aws_cloudwatch_metric_alarm.m20_errors[0], aws_cloudwatch_metric_alarm.m20_blocked[0]] : startswith(a.alarm_name, "dev-devai-") && length(coalesce(a.alarm_actions, [])) == 0])
    error_message = "Alarm names must pass the topic policy, and by default no notification is sent."
  }
}

run "blocked_and_errors_alarm_on_repeat" {
  command = plan
  variables {
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
  }
  assert {
    condition = alltrue([
      for k, field in { throttled = "throttled", postpone-failed = "postponeFailed" } :
      aws_cloudwatch_log_metric_filter.m20[k].metric_transformation[0].name == "Blocked" &&
      can(regex(trim(aws_cloudwatch_log_metric_filter.m20[k].pattern, "%"), "\"failed\":0,\"${field}\":1,\"raced\":0")) &&
      !can(regex(trim(aws_cloudwatch_log_metric_filter.m20[k].pattern, "%"), "\"failed\":2,\"${field}\":0,\"raced\":3"))
    ])
    error_message = "The blocked patterns must match a value above 0 and must not match 0."
  }
  assert {
    condition     = alltrue([for a in [aws_cloudwatch_metric_alarm.m20_blocked[0], aws_cloudwatch_metric_alarm.m20_errors[0]] : a.period == 900 && a.evaluation_periods == 3 && a.datapoints_to_alarm == 2 && a.treat_missing_data == "notBreaching"]) && aws_cloudwatch_metric_alarm.m20_blocked[0].metric_name == "Blocked"
    error_message = "Both alarms must need 2 of 3 windows."
  }
}

run "active_starts_schedule_and_notifies" {
  command = plan
  variables {
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    m20_revoke_retry_schedule_active  = true
    m20_revoke_retry_alarm_notify     = true
  }
  assert {
    condition     = aws_scheduler_schedule.m20[0].state == "ENABLED" && aws_cloudwatch_metric_alarm.m20_missed[0].actions_enabled == true
    error_message = "Active must start the schedule and the missed-run alarm."
  }
  assert {
    condition     = alltrue([for a in [aws_cloudwatch_metric_alarm.m20_stuck[0], aws_cloudwatch_metric_alarm.m20_missed[0], aws_cloudwatch_metric_alarm.m20_errors[0], aws_cloudwatch_metric_alarm.m20_blocked[0]] : one(a.alarm_actions) == "arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"])
    error_message = "Notify must use the existing topic only."
  }
}

# DEV turns everything on in one apply (dev-pinned.tfvars), without notifications.
run "one_apply_turns_all_on" {
  command = plan
  variables {
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    m20_revoke_retry_schedule_active  = true
  }
  assert {
    condition     = aws_scheduler_schedule.m20[0].state == "ENABLED" && contains([for g in aws_dynamodb_table.oauth_state.global_secondary_index : g.name], "revoke-retry-index") && length(coalesce(aws_cloudwatch_metric_alarm.m20_missed[0].alarm_actions, [])) == 0
    error_message = "One apply must create the index and a running schedule, and send no notification."
  }
  assert {
    condition     = aws_scheduler_schedule.m20[0].state == "ENABLED" && alltrue([for v in ["enabled", "schedule_enabled", "schedule_active"] : can(regex("(?m)^m20_revoke_retry_${v} += true$", file("dev-pinned.tfvars")))])
    error_message = "The committed DEV input must keep all three switches on; dropping one plans deletions or pauses the schedule."
  }
}

run "schedule_without_index_rejected" {
  command = plan
  variables {
    m20_revoke_retry_schedule_enabled = true
  }
  expect_failures = [var.m20_revoke_retry_schedule_enabled]
}

run "schedule_without_oauth_role_rejected" {
  command = plan
  variables {
    m20_revoke_retry_enabled          = true
    m20_revoke_retry_schedule_enabled = true
    u10_lambda_roles_enabled          = { oauth = false }
  }
  expect_failures = [var.m20_revoke_retry_schedule_enabled]
}

run "active_without_schedule_rejected" {
  command = plan
  variables {
    m20_revoke_retry_schedule_active = true
  }
  expect_failures = [var.m20_revoke_retry_schedule_active]
}
