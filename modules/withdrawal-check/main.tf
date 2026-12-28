# Daily check that withdrawn accounts' documents are erased within 7 days (RPL-633). Read-only.
# Tool: platform-services scripts/dev_ai_withdrawal_deadline_check.py (pinned commit in the RPL-633 brief, not in this code).
# The ZIP holds the two scripts flat at its root. The check imports dev_ai_account_erasure as a sibling module.
#
# Permissions (exact, no wildcard). The tool calls only these:
#   account-status table  dynamodb:Scan, ConsistentRead, projection accountId, accountStatus, withdrawnAt.
#                         Key of this table is accountId (not pk/sk). dynamodb:Attributes limits the read to those three.
#                         dynamodb:Select is NOT a condition here: the tool does not pass Select to Scan.
#   document hub table    dynamodb:DescribeTable (shape check), dynamodb:Query on partitions ACCT#<id> and RL#<id>#<kind>
#                         with projection pk, sk, type, schemaVersion, status. The account id is only known at run time, so the
#                         partition condition is the prefix pattern ACCT#* / RL#* (dynamodb:LeadingKeys, the only wildcard).
#   SSM                   ssm:GetParameter on the exact /dev/platform/devai-grant/account-status-table parameter.
#   logs                  CreateLogStream, PutLogEvents on this function's own log group.
# No write action, no delete, no table administration, no other table. The scheduler role may invoke this one function.

locals {
  table_arn     = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/%s"
  status_arn    = format(local.table_arn, var.account_status_table_name)
  hub_arn       = format(local.table_arn, var.document_hub_table_name)
  ssm_arn       = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/account-status-table"
  log_group     = "/aws/lambda/${var.name}"
  log_arn       = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"
  function_arn  = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${var.name}"
  handler       = "dev_ai_withdrawal_deadline_check.handler"
  schedule_name = "${var.name}-daily"

  # Metric names are fixed by the tool (EMF lines). Namespace and names must match exactly.
  metric_namespace = "DevAI/DocumentHub"

  assume_lambda = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })

  # Attribute lists: the tool's ProjectionExpression for each call. Keys (accountId; pk, sk) are included.
  status_attributes = ["accountId", "accountStatus", "withdrawnAt"]
  hub_attributes    = ["pk", "sk", "type", "schemaVersion", "status"]

  read_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "AccountStatusScanProjection"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = [local.status_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = local.status_attributes }
        }
      },
      {
        Sid      = "DocumentHubDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = [local.hub_arn]
      },
      {
        Sid      = "DocumentHubQueryProjection"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.hub_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = local.hub_attributes }
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
        }
      },
      {
        Sid      = "DevAiGrantStatusTableName"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = [local.ssm_arn]
      },
    ]
  })

  logs_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "OwnLogGroupOnly"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["${local.log_arn}:*"]
    }]
  })

  scheduler_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeThisFunctionOnly"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [local.function_arn]
    }]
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
  policy = local.read_policy
}

resource "aws_iam_role_policy" "logs" {
  name   = "logs"
  role   = aws_iam_role.check.id
  policy = local.logs_policy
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
  count              = var.schedule_enabled ? 1 : 0
  name               = "${var.name}-scheduler"
  assume_role_policy = local.assume_scheduler
  tags               = var.tags
}

resource "aws_iam_role_policy" "scheduler_invoke" {
  count  = var.schedule_enabled ? 1 : 0
  name   = "invoke-withdrawal-check"
  role   = aws_iam_role.scheduler[0].id
  policy = local.scheduler_policy
}

resource "aws_scheduler_schedule" "daily" {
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
# Window = 86400 s, aligned to UTC days. One run per day at 12:00 UTC (fixed start, no jitter), and each run lasts minutes at most, so
# each window holds exactly one run's datapoints. The run is 12 hours away from the window edge, so no late run moves into the next window.
# Cost: the result of a day is evaluated when the day's window closes (00:00 UTC, 09:00 KST), so a bad day is seen about 12 hours after
# the run, not at once. The Errors alarm is the quick signal for a crash; the Completed alarm covers a run that never reached its end.
locals {
  alarms = {
    # Crash, timeout, or an unfinished check (exit 2 and 11 are raised as errors). Per 5-minute window, the run's window.
    errors = {
      namespace = "AWS/Lambda", metric = "Errors", statistic = "Sum", period = 300, operator = "GreaterThanOrEqualToThreshold",
      threshold = 1, missing = "notBreaching", dimensions = { FunctionName = var.name }, description = "Withdrawal check function error (crash, timeout, or unfinished check).",
      on        = true, severity = "high"
    }
    # The run never finished in a day: no Completed line at all (also when the run did not start). Missing data = no Completed = alarm.
    completed-missing = {
      namespace = local.metric_namespace, metric = "WithdrawalCheckCompleted", statistic = "Sum", period = 86400, operator = "LessThanThreshold",
      threshold = 1, missing = "breaching", dimensions = {}, description = "Withdrawal check did not finish in the day (no Completed).",
      on        = var.schedule_enabled, severity = "high"
    }
    overdue = {
      namespace = local.metric_namespace, metric = "WithdrawalOverdueAccounts", statistic = "Maximum", period = 86400, operator = "GreaterThanOrEqualToThreshold",
      threshold = 1, missing = "notBreaching", dimensions = {}, description = "Withdrawn account past the 7-day document deadline. Check the runbook.",
      on        = true, severity = "high"
    }
    unreadable = {
      namespace = local.metric_namespace, metric = "WithdrawalUnreadableAccounts", statistic = "Maximum", period = 86400, operator = "GreaterThanOrEqualToThreshold",
      threshold = 1, missing = "notBreaching", dimensions = {}, description = "Withdrawn accounts that could not be checked. Not counted as clean.",
      on        = true, severity = "high"
    }
    # Lower level: a deadline within one day. Same topic, informational wording.
    due-soon = {
      namespace = local.metric_namespace, metric = "WithdrawalDueSoonAccounts", statistic = "Maximum", period = 86400, operator = "GreaterThanOrEqualToThreshold",
      threshold = 1, missing = "notBreaching", dimensions = {}, description = "Info: withdrawn accounts whose deadline is within one day.",
      on        = true, severity = "info"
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
  evaluation_periods  = 1
  comparison_operator = each.value.operator
  threshold           = each.value.threshold
  treat_missing_data  = each.value.missing
  alarm_actions       = var.alarm_topic_arns
  ok_actions          = var.alarm_topic_arns
  tags                = var.tags
}
