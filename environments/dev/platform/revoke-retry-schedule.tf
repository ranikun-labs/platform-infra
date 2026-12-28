# RPL-448 M-20, second part (platform-v2-auth-contract.md §17.2.c.1): EventBridge Scheduler calls the existing OAuth
# Lambda every 15 minutes so that token revocations that did not finish are found and finished.
# The first part (GSI revoke-retry-index and the Query grant) is m20_revoke_retry_enabled in dynamodb-platform.tf.
# Variable defaults are OFF; DEV turns it on in dev-pinned.tfvars. Enablement order and rollback: docs/runbooks/dev-oauth-revoke-retry.md.
#
# No new function, queue, SNS topic or table. The function itself is deployed by oh-my-ai (server/deploy), not by Terraform.

variable "m20_revoke_retry_schedule_enabled" {
  description = "RPL-448 M-20: creates the schedule, its role, the async retry setting, log metric filters and alarms for the OAuth revoke-retry drain. Default false plans nothing. The schedule is created paused unless m20_revoke_retry_schedule_active is true."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.m20_revoke_retry_schedule_enabled || (var.m20_revoke_retry_enabled && var.u10_lambda_roles_enabled.oauth)
    error_message = "m20_revoke_retry_schedule_enabled needs m20_revoke_retry_enabled = true (index and Query grant) and u10_lambda_roles_enabled.oauth = true (role and log group of the OAuth function)."
  }
}

variable "m20_revoke_retry_schedule_active" {
  description = "RPL-448 M-20: true starts the 15-minute calls. Default false keeps the schedule DISABLED. Set true only after the OAuth function with the scheduled entry is deployed (runbook). While its switch OAUTH_REVOKE_RETRY_ENABLED is off, a call reads and writes nothing. Set back to false to pause without deleting anything."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.m20_revoke_retry_schedule_active || var.m20_revoke_retry_schedule_enabled
    error_message = "m20_revoke_retry_schedule_active needs m20_revoke_retry_schedule_enabled = true."
  }
}

variable "m20_revoke_retry_alarm_notify" {
  description = "RPL-448 M-20: true sends the alarms to the existing topic dev-devai-alerts (environments/dev/devai-alarms). Default false: the alarms change state but send nothing. Set true only after that topic exists."
  type        = bool
  default     = false
  nullable    = false
}

locals {
  m20_schedule_on = var.m20_revoke_retry_schedule_enabled ? 1 : 0

  # Unqualified name (the old target, $LATEST). RPL-647: the target is alias live once devai_oauth_live_route_enabled is on
  # (m20_scheduler_target_arn below). Alarms that use the FunctionName dimension count every alias, so they need no change.
  m20_oauth_function_name = local.u10_lambda_functions.oauth
  m20_oauth_function_arn  = local.devai_oauth_allowed_arn

  # The dev-devai- prefix is required: the topic policy of dev-devai-alerts accepts only alarms with that name prefix.
  m20_alarm_prefix   = "${local.platform_table_env}-devai-oauth-revoke-retry"
  m20_schedule_group = "${local.m20_oauth_function_name}-revoke-retry"
  m20_metric_space   = "DevAi/OAuthRevokeRetry"
  m20_alarm_actions  = var.m20_revoke_retry_alarm_notify ? ["arn:aws:sns:${var.aws_region}:${var.aws_account_id}:dev-devai-alerts"] : []

  # Fixed event with exactly these two keys (oh-my-ai server/oauth/scheduled-event.mjs). Extra keys can make the function
  # treat the event as HTTP.
  m20_schedule_input = jsonencode({ source = "aws.scheduler", task = "revoke-retry-drain" })

  # Only schedules of this group in this account may use the role (confused deputy guard).
  m20_scheduler_trust = {
    Version = "2012-10-17"
    Statement = [{
      Sid       = "SchedulerAssumeOwnGroupOnly"
      Effect    = "Allow"
      Action    = ["sts:AssumeRole"]
      Principal = { Service = ["scheduler.amazonaws.com"] }
      Condition = { StringEquals = {
        "aws:SourceAccount" = var.aws_account_id
        "aws:SourceArn"     = "arn:aws:scheduler:${var.aws_region}:${var.aws_account_id}:schedule-group/${local.m20_schedule_group}"
      } }
    }]
  }

  # §17.3: InvokeFunction on one function, nothing else. No permissions boundary: dev-platform-lambda allows no
  # lambda:InvokeFunction, so attaching it would block the call.
  # RPL-647: the scheduler follows the OAuth live switch. Default (both switches off): only the unqualified ARN, as before.
  # The :live ARN is allowed as soon as the alias exists (step 1), so the right is already there before the target moves
  # (step 2) and is still there after the target moves back (rollback to the unqualified ARN). The target itself follows
  # devai_oauth_live_route_enabled only. Step 3 removes the unqualified ARN, so the scheduler no longer can invoke $LATEST.
  m20_scheduler_resources = concat(
    var.devai_oauth_legacy_permission_removed ? [] : [local.m20_oauth_function_arn],
    local.devai_oauth_alias_on == 1 ? [local.devai_oauth_live_arn] : [],
  )
  m20_scheduler_target_arn = var.devai_oauth_live_route_enabled ? local.devai_oauth_live_arn : local.m20_oauth_function_arn
  m20_live_config_on       = local.m20_schedule_on * local.devai_oauth_live_on

  m20_scheduler_policy = {
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeOauthFunctionOnly"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = local.m20_scheduler_resources
    }]
  }

  # Lambda writes console lines as "time id level {json}", so JSON patterns do not match. A plain term and a regex do.
  # run: one line per run. A run with the server switch off writes revoke_retry_disabled instead, so it counts as missed.
  # stuck-log: written once per marker (contract). stuck-run: the run line with stuck > 0, repeated on later runs, so a
  # lost stuck-log line does not hide it. invalid-scope: a marker the function will not touch until a person looks at it.
  # throttled, postpone-failed: the run stopped or could not save its progress, but ended normally, so Lambda Errors stays 0.
  # A marker read refused by a throughput limit is counted in throttled; any other marker read failure ends in Lambda Errors.
  m20_log_filters = var.m20_revoke_retry_schedule_enabled ? {
    run             = { pattern = "revoke_retry_run", metric = "Runs" }
    stuck-log       = { pattern = "revoke_retry_stuck", metric = "NeedsAttention" }
    stuck-run       = { pattern = "%stuck\\W+[1-9]%", metric = "NeedsAttention" }
    invalid-scope   = { pattern = "revoke_retry_invalid_scope", metric = "NeedsAttention" }
    throttled       = { pattern = "%throttled\\W+[1-9]%", metric = "Blocked" }
    postpone-failed = { pattern = "%postponeFailed\\W+[1-9]%", metric = "Blocked" }
  } : {}
}

resource "aws_iam_role" "m20_scheduler" {
  count              = local.m20_schedule_on
  name               = "${local.m20_schedule_group}-scheduler"
  assume_role_policy = jsonencode(local.m20_scheduler_trust)
  tags               = var.tags
}

resource "aws_iam_role_policy" "m20_scheduler" {
  count  = local.m20_schedule_on
  name   = "invoke-oauth-function"
  role   = aws_iam_role.m20_scheduler[0].name
  policy = jsonencode(local.m20_scheduler_policy)
}

resource "aws_scheduler_schedule_group" "m20" {
  count = local.m20_schedule_on
  name  = local.m20_schedule_group
  tags  = var.tags
}

resource "aws_scheduler_schedule" "m20" {
  count               = local.m20_schedule_on
  name                = "revoke-retry-drain"
  group_name          = aws_scheduler_schedule_group.m20[0].name
  state               = var.m20_revoke_retry_schedule_active ? "ENABLED" : "DISABLED"
  schedule_expression = "rate(15 minutes)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = local.m20_scheduler_target_arn
    role_arn = aws_iam_role.m20_scheduler[0].arn
    input    = local.m20_schedule_input

    # No retry here either: the next schedule does the same work.
    retry_policy {
      maximum_retry_attempts       = 0
      maximum_event_age_in_seconds = 900
    }
  }

  # The table is listed so that a single apply starts the calls only after the index is ACTIVE.
  depends_on = [aws_iam_role_policy.m20_scheduler, aws_lambda_function_event_invoke_config.m20_oauth, aws_lambda_function_event_invoke_config.m20_oauth_live, aws_dynamodb_table.oauth_state]
}

# A failed run is not repeated by Lambda: runs would overlap and go over the write limit. The next schedule is the retry.
# Affects asynchronous calls only. API Gateway calls this function synchronously, so HTTP requests are unchanged.
resource "aws_lambda_function_event_invoke_config" "m20_oauth" {
  count                        = local.m20_schedule_on
  function_name                = local.m20_oauth_function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 900
}

# RPL-647: the same no-retry setting on alias live, the qualifier the scheduler calls once the OAuth live switch is on.
# Created before the schedule target moves (depends_on above). Destroyed after it moves back (switch off).
resource "aws_lambda_function_event_invoke_config" "m20_oauth_live" {
  count                        = local.m20_live_config_on
  function_name                = local.m20_oauth_function_name
  qualifier                    = "live"
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 900
  depends_on                   = [aws_lambda_alias.devai_oauth_live]
}

resource "aws_cloudwatch_log_metric_filter" "m20" {
  for_each       = local.m20_log_filters
  name           = "${local.m20_alarm_prefix}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.u10_lambda["oauth"].name
  pattern        = each.value.pattern

  metric_transformation {
    name      = each.value.metric
    namespace = local.m20_metric_space
    value     = "1"
  }
}

# A revocation failed five times or more, or its marker is incomplete. Someone has to look at it.
resource "aws_cloudwatch_metric_alarm" "m20_stuck" {
  count               = local.m20_schedule_on
  alarm_name          = "${local.m20_alarm_prefix}-stuck"
  alarm_description   = "A token revocation failed 5 times or more, or its marker is incomplete. See docs/runbooks/dev-oauth-revoke-retry.md."
  namespace           = local.m20_metric_space
  metric_name         = "NeedsAttention"
  statistic           = "Sum"
  period              = 3600 # The longest wait between two tries of one marker is 1 hour.
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.m20_alarm_actions
  ok_actions          = local.m20_alarm_actions
}

# Contract (f): no run for N hours, N = 1 (four missed runs). Counted from the run log, not from Lambda Invocations:
# the function also serves HTTP, so user traffic would hide a schedule that stopped. Silent while paused.
resource "aws_cloudwatch_metric_alarm" "m20_missed" {
  count               = local.m20_schedule_on
  alarm_name          = "${local.m20_alarm_prefix}-missed"
  alarm_description   = "The revoke-retry drain has not run for 1 hour. See docs/runbooks/dev-oauth-revoke-retry.md."
  namespace           = local.m20_metric_space
  metric_name         = "Runs"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  actions_enabled     = var.m20_revoke_retry_schedule_active
  alarm_actions       = local.m20_alarm_actions
  ok_actions          = local.m20_alarm_actions
}

# Storage keeps refusing the runs (2 of the last 3), so the remaining markers are not finished although every run ends normally.
resource "aws_cloudwatch_metric_alarm" "m20_blocked" {
  count               = local.m20_schedule_on
  alarm_name          = "${local.m20_alarm_prefix}-blocked"
  alarm_description   = "Storage limits or errors stopped the revoke-retry drain in 2 of the last 3 windows. See docs/runbooks/dev-oauth-revoke-retry.md."
  namespace           = local.m20_metric_space
  metric_name         = "Blocked"
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.m20_alarm_actions
  ok_actions          = local.m20_alarm_actions
}

# Contract (f): errors in 2 of the last 3 windows of 15 minutes, so a run that keeps failing is reported and one failure is not.
# The devai-alarms root also watches Errors of this function, but at 3 in 5 minutes, which one call per 15 minutes never reaches.
resource "aws_cloudwatch_metric_alarm" "m20_errors" {
  count               = local.m20_schedule_on
  alarm_name          = "${local.m20_alarm_prefix}-errors"
  alarm_description   = "The OAuth function failed in 2 of the last 3 windows of 15 minutes (scheduled run or HTTP). See docs/runbooks/dev-oauth-revoke-retry.md."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = local.m20_oauth_function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.m20_alarm_actions
  ok_actions          = local.m20_alarm_actions
}

output "m20_scheduler_policy_json" {
  description = "Trust and permission policy of the revoke-retry scheduler role. Null while the schedule is off, so the default plan has no output change."
  value       = var.m20_revoke_retry_schedule_enabled ? jsonencode({ trust = local.m20_scheduler_trust, permissions = local.m20_scheduler_policy }) : null
}
