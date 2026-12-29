# Daily check that withdrawn accounts' documents are erased within 5 days (120 hours) (RPL-633). Read-only.
# Tool: platform-services scripts/dev_ai_withdrawal_deadline_check.py (pinned commit in the RPL-633 brief, not in this code).
# The ZIP holds the two scripts flat at its root. The check imports dev_ai_account_erasure as a sibling module.
#
# Permissions (exact, no wildcard). The tool calls only these:
#   account-status table  dynamodb:Scan, ConsistentRead, projection accountId, accountStatus, withdrawnAt.
#                         Key of this table is accountId (not pk/sk). dynamodb:Attributes limits the read to those three.
#                         dynamodb:Select = SPECIFIC_ATTRIBUTES is required on the Scan and Query statements (the tool sends it).
#   document hub table    dynamodb:DescribeTable (shape check), dynamodb:Query on partitions ACCT#<id> and RL#<id>#<kind>
#                         with projection pk, sk, type, schemaVersion, status. The account id is only known at run time, so the
#                         partition condition is the prefix pattern ACCT#* / RL#* (dynamodb:LeadingKeys, the only wildcard).
#   SSM                   ssm:GetParameter on the exact /dev/platform/devai-grant/account-status-table parameter.
#   logs                  CreateLogStream, PutLogEvents on this function's own log group.
# No write action, no delete, no table administration, no other table. The scheduler role may invoke this one function.

locals {
  handler       = "dev_ai_withdrawal_deadline_check.handler"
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

# Statements live in modules/withdrawal-check-policy (shared with the boundary in environments/dev/release-boundaries).
module "policy" {
  source = "../withdrawal-check-policy"

  aws_region                = var.aws_region
  aws_account_id            = var.aws_account_id
  function_name             = var.name
  account_status_table_name = var.account_status_table_name
  document_hub_table_name   = var.document_hub_table_name
}

# ---- Function role (read-only, under the caller's boundary)
resource "aws_iam_role" "check" {
  name                 = "${var.name}-exec"
  assume_role_policy   = local.assume_lambda
  permissions_boundary = var.permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "read" {
  name   = "read-withdrawal-state"
  role   = aws_iam_role.check.id
  policy = module.policy.read_policy_json
}

resource "aws_iam_role_policy" "logs" {
  name   = "logs"
  role   = aws_iam_role.check.id
  policy = module.policy.logs_policy_json
}

resource "aws_cloudwatch_log_group" "check" {
  name              = local.log_group
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# ---- Function. Code and version come from variables only (no release tool for this function yet).
# Errors: the handler raises for exit codes 2 and 11, so a usage error or an unfinished check is a Lambda error.
# Exit code 10 (an overdue account) returns normally and is reported by the Overdue metric alarm, not by Errors.
resource "aws_lambda_function" "check" {
  function_name                  = var.name
  role                           = aws_iam_role.check.arn
  runtime                        = "python3.13"
  handler                        = local.handler
  architectures                  = ["x86_64"]
  memory_size                    = var.memory_mb
  timeout                        = var.timeout_seconds
  reserved_concurrent_executions = 1 # one run at a time: the check reads the whole status table
  publish                        = false
  tags                           = var.tags

  s3_bucket         = var.package_s3_bucket
  s3_key            = var.package_s3_key
  s3_object_version = var.package_s3_object_version
  source_code_hash  = var.package_source_code_hash

  environment {
    variables = {
      DEV_AI_ACCOUNT_STATUS_TABLE = var.account_status_table_name
      DEV_AI_DOCUMENT_HUB_TABLE   = var.document_hub_table_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.check, aws_iam_role_policy.read, aws_iam_role_policy.logs]
}

# RPL-633: the package hash check reads the function after AWS has stored it.
# A postcondition on the resource's code_sha256 is evaluated at plan time with the stored (old) hash when the package
# changes, so every later code update failed at plan. Reading through a data source that depends on the function
# defers the read to apply when the function changes, and reads it at plan otherwise. Any pending change on the function (not only the package) defers the read.
# A mismatch still fails the apply (fail closed). The apply role already reads the function (the resource refresh does).
data "aws_lambda_function" "check" {
  function_name = aws_lambda_function.check.function_name
  depends_on    = [aws_lambda_function.check]

  lifecycle {
    postcondition {
      condition     = self.code_sha256 == var.package_source_code_hash
      error_message = "The deployed package hash differs from package_source_code_hash. Stop: the object is not the reviewed build."
    }
  }
}

# No automatic retry. A failed run is seen in the alarms and the next daily run repeats the check.
# A retry could repeat a run inside the same day and emit Completed or Errors twice. The alarms still give the same answer (Sum >= 1
# and Maximum are unaffected), but a second run is not needed for a read-only check.
resource "aws_lambda_function_event_invoke_config" "check" {
  function_name                = aws_lambda_function.check.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 60
}

# ---- Daily schedule (EventBridge Scheduler). UTC, no flexible window: the start time is exact.
resource "aws_iam_role" "scheduler" {
  count                = var.schedule_enabled ? 1 : 0
  name                 = "${var.name}-scheduler"
  assume_role_policy   = local.assume_scheduler
  permissions_boundary = var.scheduler_permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "scheduler_invoke" {
  count  = var.schedule_enabled ? 1 : 0
  name   = "invoke-withdrawal-check"
  role   = aws_iam_role.scheduler[0].id
  policy = module.policy.scheduler_policy_json
}

resource "aws_scheduler_schedule" "daily" {
  # RPL-633: the schedule waits for the package hash check (the data read below). A failed check keeps it off.
  depends_on = [data.aws_lambda_function.check]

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
    arn      = aws_lambda_function.check.arn
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({})

    retry_policy {
      maximum_retry_attempts       = 0
      maximum_event_age_in_seconds = 60
    }
  }
}

# ---- Alarms. Names start with dev-devai- (the alert topic accepts only that prefix). All use the caller's topics.
#
# Each alarm says what it means in its own window:
#   errors               5-minute windows, 1 of 1. A crash shows in the run's own window.
#   completed-missing    1-hour windows, 26 of 26 breaching (Sum < 1, missing data = breaching). Means: no Completed in the last 26 hours.
#                        One run a day at a fixed 12:00 UTC puts a Completed in every 26-hour span (26 > 24), so a healthy schedule never
#                        has 26 empty hours in a row. Only on the schedule (below).
#   overdue, unreadable, due-soon
#                        1-hour windows, 1 of 24 (Maximum >= 1, missing = not breaching). Any of the last 24 hours with a count >= 1
#                        keeps the alarm on, so a run that ends at 12:xx UTC shows within the hour, and the alarm clears about a day later
#                        unless the next run repeats the count. The run does not have to wait for the day's end.
# Unverified (UNKNOWN, AWS not called): the evaluation window limit for 26 evaluations, and whether an alarm that stays in ALARM repeats
# its notification. See docs/runbooks/dev-withdrawal-check.md, section 4.
locals {
  alarms = {
    errors = {
      namespace   = "AWS/Lambda", metric = "Errors", statistic = "Sum", period = 300, evaluations = 1, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = { FunctionName = var.name },
      description = "Withdrawal check function error (crash, timeout, or unfinished check).", on = true, severity = "high"
    }
    completed-missing = {
      namespace   = local.metric_namespace, metric = "WithdrawalCheckCompleted", statistic = "Sum", period = 3600, evaluations = 26, datapoints = 26,
      operator    = "LessThanThreshold", threshold = 1, missing = "breaching", dimensions = {},
      description = "No withdrawal check completed in the last 26 hours.", on = var.schedule_enabled, severity = "high"
    }
    overdue = {
      namespace   = local.metric_namespace, metric = "WithdrawalOverdueAccounts", statistic = "Maximum", period = 3600, evaluations = 24, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Withdrawn account past the 5-day (120-hour) document deadline. Check the runbook.", on = true, severity = "high"
    }
    unreadable = {
      namespace   = local.metric_namespace, metric = "WithdrawalUnreadableAccounts", statistic = "Maximum", period = 3600, evaluations = 24, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Withdrawn accounts that could not be checked. Not counted as clean.", on = true, severity = "high"
    }
    # Lower level: a deadline within one day. Same topic, informational wording.
    due-soon = {
      namespace   = local.metric_namespace, metric = "WithdrawalDueSoonAccounts", statistic = "Maximum", period = 3600, evaluations = 24, datapoints = 1,
      operator    = "GreaterThanOrEqualToThreshold", threshold = 1, missing = "notBreaching", dimensions = {},
      description = "Info: withdrawn accounts whose deadline is within one day.", on = true, severity = "info"
    }
  }
  enabled_alarms = { for key, alarm in local.alarms : key => alarm if alarm.on }
}

resource "aws_cloudwatch_metric_alarm" "check" {
  for_each = local.enabled_alarms

  alarm_name          = "dev-devai-withdrawal-check-${each.key}"
  alarm_description   = "${each.value.description} Severity: ${each.value.severity}. Runbook: docs/runbooks/dev-withdrawal-check.md"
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
