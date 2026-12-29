# Daily erase of withdrawn accounts' Dev AI document-hub rows (RPL-633). Off by default: the root creates this module only on its switch.
# Tool: dev_ai_withdrawal_hub_erase.py (platform-services). The ZIP holds the reviewed tool scripts flat at its root.
# Deletion target: the document-hub rows (ACCT#, RL#) of withdrawn accounts only. Sign-up data, the account-status row and other
# products' data are never deleted by this function.
# Permissions: modules/withdrawal-erase-policy (exact statements, no PutItem or batch verb, no account-status write, no other table).
# UpdateItem can create an item when its key is absent, so "no insert" is not a guarantee by itself; the keys are limited to ACCT#*.
# Mode: preview (default) counts and reports only. execute deletes document rows of withdrawn accounts from +24h after withdrawal until the +120h deadline (accounts past the deadline are still erased and counted as deadline_exceeded). Changing the mode
# changes one environment variable and the role's three write statements (only in execute). No resource is added or removed.
# Order is in docs/runbooks/dev-withdrawal-erase.md.

locals {
  handler       = "dev_ai_withdrawal_hub_erase.handler"
  log_group     = "/aws/lambda/${var.name}"
  schedule_name = "${var.name}-daily"

  # Metric names are fixed by the tool (EMF lines). Namespace and names must match exactly.
  metric_namespace = "DevAI/DocumentHub"

  assume_lambda = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })

  assume_scheduler = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = var.aws_account_id } }
    }]
  })
}

# Statements live in modules/withdrawal-erase-policy (shared with the ceiling in environments/dev/release-boundaries).
module "policy" {
  source        = "../withdrawal-erase-policy"
  write_enabled = var.mode == "execute"

  aws_region                = var.aws_region
  aws_account_id            = var.aws_account_id
  function_name             = var.name
  account_status_table_name = var.account_status_table_name
  document_hub_table_name   = var.document_hub_table_name
}

resource "aws_iam_role" "erase" {
  name                 = "${var.name}-exec"
  assume_role_policy   = local.assume_lambda
  permissions_boundary = var.permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "erase" {
  name   = "erase-withdrawn-hub-documents"
  role   = aws_iam_role.erase.id
  policy = module.policy.erase_policy_json
}

resource "aws_iam_role_policy" "logs" {
  name   = "logs"
  role   = aws_iam_role.erase.id
  policy = module.policy.logs_policy_json
}

resource "aws_cloudwatch_log_group" "erase" {
  name              = local.log_group
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# ---- Function. Code and version come from variables only.
# Reserved concurrency 1: one run at a time, so two runs never delete the same rows. Async and schedule retries are 0: a failed
# run is seen in the alarms and the next daily run repeats the check, which is safe because the tool is idempotent by design.
resource "aws_lambda_function" "erase" {
  function_name                  = var.name
  role                           = aws_iam_role.erase.arn
  runtime                        = "python3.13"
  handler                        = local.handler
  architectures                  = ["x86_64"]
  memory_size                    = var.memory_mb
  timeout                        = var.timeout_seconds
  reserved_concurrent_executions = 1
  publish                        = false
  tags                           = var.tags

  s3_bucket         = var.package_s3_bucket
  s3_key            = var.package_s3_key
  s3_object_version = var.package_s3_object_version
  source_code_hash  = var.package_source_code_hash

  environment {
    variables = merge({
      DEV_AI_ACCOUNT_STATUS_TABLE = var.account_status_table_name
      DEV_AI_DOCUMENT_HUB_TABLE   = var.document_hub_table_name
      # Names are the platform-services tool names (dev_ai_withdrawal_hub_erase.py). Start, deadline and batch are the Product-confirmed values.
      DEV_AI_HUB_ERASE_START_HOURS    = tostring(var.start_after_hours)
      DEV_AI_HUB_ERASE_DEADLINE_HOURS = tostring(var.deadline_hours)
      DEV_AI_HUB_ERASE_BATCH_SIZE     = tostring(var.batch_size)
    }, { for k, v in { DEV_AI_WITHDRAWAL_HUB_ERASE_MODE = "EXECUTE_V1" } : k => v if var.mode == "execute" })
  }

  depends_on = [aws_cloudwatch_log_group.erase, aws_iam_role_policy.erase, aws_iam_role_policy.logs]
}

# RPL-633: the package hash check reads the function after AWS has stored it.
# A postcondition on the resource's code_sha256 is evaluated at plan time with the stored (old) hash when the package
# changes, so every later code update failed at plan. Reading through a data source that depends on the function
# defers the read to apply when the function changes, and reads it at plan otherwise. Any pending change on the function (not only the package) defers the read.
# A mismatch still fails the apply (fail closed). The apply role already reads the function (the resource refresh does).
data "aws_lambda_function" "erase" {
  function_name = aws_lambda_function.erase.function_name
  depends_on    = [aws_lambda_function.erase]

  lifecycle {
    postcondition {
      condition     = self.code_sha256 == var.package_source_code_hash
      error_message = "The deployed package hash differs from package_source_code_hash. Stop: the object is not the reviewed build."
    }
  }
}

resource "aws_lambda_function_event_invoke_config" "erase" {
  function_name                = aws_lambda_function.erase.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 60
}

# ---- Daily schedule. 11:00 UTC (20:00 Korea time), exact start, no flexible window, no retry.
resource "aws_iam_role" "scheduler" {
  count                = var.schedule_enabled ? 1 : 0
  name                 = "${var.name}-scheduler"
  assume_role_policy   = local.assume_scheduler
  permissions_boundary = var.scheduler_permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "scheduler_invoke" {
  count  = var.schedule_enabled ? 1 : 0
  name   = "invoke-withdrawn-hub-erase"
  role   = aws_iam_role.scheduler[0].id
  policy = module.policy.scheduler_policy_json
}

resource "aws_scheduler_schedule" "daily" {
  # RPL-633: the schedule waits for the package hash check (the data read below). A failed check keeps it off.
  depends_on = [data.aws_lambda_function.erase]

  count                        = var.schedule_enabled ? 1 : 0
  name                         = local.schedule_name
  group_name                   = "default"
  schedule_expression          = var.schedule_expression
  schedule_expression_timezone = "UTC"
  state                        = "ENABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.erase.arn
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({})

    retry_policy {
      maximum_retry_attempts       = 0
      maximum_event_age_in_seconds = 60
    }
  }
}

# ---- Alarms. Names start with dev-devai- (the alert topic accepts only that prefix). All use the caller's topics.
# Metric names are the tool's own (namespace DevAI/DocumentHub, prefix WithdrawalHubErase, no dimensions).
#   errors            AWS/Lambda Errors, 5-minute windows, 1 of 1. A crash or timeout shows in the run's own window.
#   deadline-near     DeadlineNear >= 1 in 1-hour windows, 1 of 12. Accounts within 48 hours of the deadline (the detailed
#                     definition is in runbook section 5 only; the tool's NEAR_SECONDS is 2 days).
#   deadline-exceeded DeadlineExceeded >= 1, 1 of 1. Accounts already past the deadline (still erased, reported here).
#   backlog           Backlog > 10, 1 of 12. Accounts left after a run: more than one run's cap is waiting.
#                     (The old mass-withdrawal metric WithdrawalsLast24Hours has no source in the tool, so it was replaced.)
#   config-rejected   ConfigRejected >= 1, 5-minute windows, 1 of 1. Bad environment values.
#   failed            Failed Sum >= 1, 1-hour windows, 1 of 1, missing data = not breaching (no-signal is heartbeat's job).
#   unreadable        Unreadable Maximum >= 1, 1-hour windows, 1 of 1, missing data = not breaching. A status or hub table row that could not be read.
#   heartbeat         Heartbeat Sum < 1 over 26 one-hour windows, 26 of 26, missing data = breaching. Only when the schedule is on.
#                     The tool sends Heartbeat on every completed run, so a silent day or a renamed metric shows as an alarm.
locals {
  alarms = {
    errors = {
      namespace   = "AWS/Lambda", metric = "Errors", statistic = "Sum", period = 300, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = { FunctionName = var.name },
      description = "Withdrawn-document erase function error (crash, timeout, or unfinished run).", on = true
    }
    deadline-near = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseDeadlineNear", statistic = "Maximum", period = 3600, evaluations = 12, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Erase deadline near: withdrawn accounts within 48 hours of the deadline and not yet erased. Runbook section 5.", on = true
    }
    deadline-exceeded = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseDeadlineExceeded", statistic = "Maximum", period = 3600, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Erase deadline exceeded: withdrawn accounts past the deadline. They are still erased. Runbook section 5.", on = true
    }
    backlog = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseBacklog", statistic = "Maximum", period = 3600, evaluations = 12, datapoints = 1,
      operator    = "GreaterThanThreshold", threshold = 10, missing = "notBreaching", dimensions = {},
      description = "Erase backlog above one run's cap (10). Check before any extra run. Runbook section 5.", on = true
    }
    config-rejected = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseConfigRejected", statistic = "Maximum", period = 300, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Erase function refused its configuration (window or batch values). Runbook section 5.", on = true
    }
    failed = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseFailed", statistic = "Sum", period = 3600, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Erase run failed: accounts whose erase did not finish. Runbook section 5.", on = true
    }
    unreadable = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseUnreadable", statistic = "Maximum", period = 3600, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Erase run could not read a row (status or hub table) it needed. Runbook section 5.", on = true
    }
    heartbeat = {
      namespace   = local.metric_namespace, metric = "WithdrawalHubEraseHeartbeat", statistic = "Sum", period = 3600, evaluations = 26, datapoints = 26,
      operator    = "LessThanThreshold", threshold = 1, missing = "breaching", dimensions = {},
      description = "No withdrawn-document erase run completed in 26 hours, or the metric name is wrong. Runbook section 5.", on = var.schedule_enabled
    }
  }
  enabled_alarms = { for key, alarm in local.alarms : key => alarm if alarm.on }
}

resource "aws_cloudwatch_metric_alarm" "erase" {
  for_each = local.enabled_alarms

  alarm_name          = "dev-devai-withdrawal-erase-${each.key}"
  alarm_description   = "${each.value.description} Runbook: docs/runbooks/dev-withdrawal-erase.md"
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  period              = each.value.period
  evaluation_periods  = each.value.evaluations
  datapoints_to_alarm = each.value.datapoints
  comparison_operator = each.value.operator
  threshold           = each.value.threshold
  treat_missing_data  = each.value.missing
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = var.tags
}
