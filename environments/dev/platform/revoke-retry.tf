# M-20 (RPL-448): 15-minute retry trigger for snapshot revocations (design: platform-v2-auth-contract.md §8.5, §9.6.5).
#
# OWNER_GATE. Only a STUB is deployed (handler/revoke_retry.py, always fails). Real retry logic does not exist yet.
# Off by default: revoke_retry_enabled = false plans nothing. Keep it false until the real handler is approved.
#
# Pieces when enabled:
#   1. Dedicated retry role dev-platform-snapshot-revoke-retry-exec, with the dev-platform-lambda boundary. It may Query
#      pending-revoke-index only and UpdateItem the snapshot-session-revocation table only. Own log group write only.
#   2. Stub Lambda dev-platform-revoke-retry, running on that role.
#   3. EventBridge Scheduler rate(15 minutes) invokes the stub. The scheduler role may invoke that one ARN.
#   4. Alarms: Lambda Errors, Scheduler failed-to-target, missed schedule. Actions only if revoke_retry_alarm_topic_arn is set.
#
# Why a separate role: snapshot_revoke must stay UpdateItem-only (design §9.6.1, U-10 test). The OAuth role is unchanged.
# No index is added. The existing pending-revoke-index already holds the sparse PENDING key set.
# No SNS topic or subscription is created here (OWNER_GATE, see revoke_retry_alarm_topic_arn).

variable "revoke_retry_enabled" {
  description = "M-20 (RPL-448, OWNER_GATE): creates the retry role, the stub retry Lambda, the 15-minute scheduler and its alarms. False plans nothing. True needs u10_lambda_roles_enabled.snapshot_revoke = true and lambda_permissions_boundary_arn set."
  type        = bool
  default     = false
  validation {
    condition     = !var.revoke_retry_enabled || (var.u10_lambda_roles_enabled.snapshot_revoke && var.lambda_permissions_boundary_arn != null)
    error_message = "revoke_retry_enabled requires u10_lambda_roles_enabled.snapshot_revoke = true and lambda_permissions_boundary_arn set."
  }
}

variable "revoke_retry_alarm_topic_arn" {
  description = "OWNER_GATE: ARN of an EXISTING approved operations SNS topic for the M-20 alarms. Null (default) gives the alarms no actions. No topic or subscription is created here."
  type        = string
  default     = null
  validation {
    condition     = var.revoke_retry_alarm_topic_arn == null || can(regex("^arn:aws:sns:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]+$", var.revoke_retry_alarm_topic_arn))
    error_message = "revoke_retry_alarm_topic_arn must be null or an SNS topic ARN."
  }
}

locals {
  revoke_retry_on = var.revoke_retry_enabled ? 1 : 0

  revoke_retry_function_name = "${local.u10_lambda_functions.snapshot_revoke}-retry"
  revoke_retry_function_arn  = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.revoke_retry_function_name}"
  revoke_retry_log_group_arn = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${local.revoke_retry_function_name}"

  # The only index this feature reads. Reused, not added: the existing sparse GSI on pendingRevoke.
  revoke_retry_pending_index_arn = "${local.u10_snapshot_revocation_arn}/index/pending-revoke-index"

  revoke_retry_alarm_actions = var.revoke_retry_alarm_topic_arn == null ? [] : [var.revoke_retry_alarm_topic_arn]

  revoke_retry_assume_json = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "LambdaAssume"
      Effect    = "Allow"
      Action    = ["sts:AssumeRole"]
      Principal = { Service = ["lambda.amazonaws.com"] }
    }]
  })

  # Retry role: Query on pending-revoke-index, UpdateItem on the table, own log group. Nothing else.
  revoke_retry_role_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "OwnLogGroupWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${local.revoke_retry_log_group_arn}:*"]
      },
      {
        Sid      = "PendingRevokeIndexQueryOnly"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.revoke_retry_pending_index_arn]
      },
      {
        # Same three conditions as snapshot_revoke (lambda-dynamodb-iam.tf, §17.2.d). ttl is never in the list.
        Sid      = "RevocationTableUpdateOnly"
        Effect   = "Allow"
        Action   = ["dynamodb:UpdateItem"]
        Resource = [local.u10_snapshot_revocation_arn]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "sid", "revokedAt", "serverRevokeState", "pendingRevoke"] }
          Null                        = { "dynamodb:Attributes" = "false" }
          StringEquals                = { "dynamodb:ReturnValues" = ["NONE"] }
        }
      },
    ]
  }

  revoke_retry_scheduler_assume_json = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "SchedulerAssumeFromOwnAccount"
      Effect    = "Allow"
      Action    = ["sts:AssumeRole"]
      Principal = { Service = ["scheduler.amazonaws.com"] }
      Condition = { StringEquals = { "aws:SourceAccount" = var.aws_account_id } }
    }]
  })

  # Scheduler role: invoke exactly the retry function.
  # KNOWN LIMITATION (MINOR-1, Delta review): no permissions boundary on purpose. dev-platform-lambda allow-lists only
  # DynamoDB and log actions, so attaching it would deny lambda:InvokeFunction. Its identity policy is already one ARN.
  revoke_retry_scheduler_policy = {
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeRevokeRetryOnly"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [local.revoke_retry_function_arn]
    }]
  }
}

# Stub package. Read only when enabled.
data "archive_file" "revoke_retry" {
  count       = local.revoke_retry_on
  type        = "zip"
  source_file = "${path.module}/handler/revoke_retry.py"
  output_path = "${path.module}/.terraform/revoke-retry-handler.zip"
}

resource "aws_iam_role" "revoke_retry" {
  count                = local.revoke_retry_on
  name                 = "${local.revoke_retry_function_name}-exec"
  assume_role_policy   = local.revoke_retry_assume_json
  permissions_boundary = var.lambda_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.lambda_permissions_boundary_arn != null
      error_message = "lambda_permissions_boundary_arn is required when revoke_retry_enabled is true."
    }
  }
}

resource "aws_iam_role_policy" "revoke_retry" {
  count  = local.revoke_retry_on
  name   = "${local.revoke_retry_function_name}-dynamodb"
  role   = aws_iam_role.revoke_retry[0].name
  policy = jsonencode(local.revoke_retry_role_policy)
}

resource "aws_cloudwatch_log_group" "revoke_retry" {
  count             = local.revoke_retry_on
  name              = "/aws/lambda/${local.revoke_retry_function_name}"
  retention_in_days = 14
  tags              = var.tags
}

resource "aws_lambda_function" "revoke_retry" {
  count         = local.revoke_retry_on
  function_name = local.revoke_retry_function_name
  role          = aws_iam_role.revoke_retry[0].arn
  runtime       = "python3.12"
  handler       = "revoke_retry.handler"
  filename      = one(data.archive_file.revoke_retry[*].output_path)
  # STUB: always fails (see handler). Replace with the approved handler package (OWNER_GATE).
  source_code_hash               = one(data.archive_file.revoke_retry[*].output_base64sha256)
  timeout                        = 10
  memory_size                    = 128
  reserved_concurrent_executions = 2 # OWNER_GATE O-10 (Lambda concurrency cap), provisional value.

  environment {
    variables = {
      REVOKE_TABLE         = aws_dynamodb_table.snapshot_session_revocation.name
      REVOKE_PENDING_INDEX = "pending-revoke-index"
    }
  }

  # No function URL. Design §11 forbids direct calls that bypass the approved entry path.
  tags = var.tags

  depends_on = [aws_iam_role_policy.revoke_retry, aws_cloudwatch_log_group.revoke_retry]
}

resource "aws_iam_role" "revoke_retry_scheduler" {
  count              = local.revoke_retry_on
  name               = "${local.revoke_retry_function_name}-scheduler"
  assume_role_policy = local.revoke_retry_scheduler_assume_json
  tags               = var.tags
}

resource "aws_iam_role_policy" "revoke_retry_scheduler" {
  count  = local.revoke_retry_on
  name   = "${local.revoke_retry_function_name}-invoke"
  role   = aws_iam_role.revoke_retry_scheduler[0].name
  policy = jsonencode(local.revoke_retry_scheduler_policy)
}

# Every 15 minutes (the interval is a placeholder: O-7 is unresolved, see README). Flexible window OFF.
resource "aws_scheduler_schedule" "revoke_retry" {
  count               = local.revoke_retry_on
  name                = "${local.revoke_retry_function_name}-schedule"
  group_name          = "default"
  schedule_expression = "rate(15 minutes)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.revoke_retry[0].arn
    role_arn = aws_iam_role.revoke_retry_scheduler[0].arn

    # OWNER_GATE O-7: retry count and event age are not decided. 900 s = one period, so a stale event is dropped.
    retry_policy {
      maximum_event_age_in_seconds = 900
      maximum_retry_attempts       = 2
    }
  }
}

# Alarms. Actions only when revoke_retry_alarm_topic_arn is set (OWNER_GATE). Otherwise they only show in the console.
#
# Errors: any failed invocation. The stub fails on purpose, so this alarm fires until the real handler lands.
resource "aws_cloudwatch_metric_alarm" "revoke_retry_errors" {
  count               = local.revoke_retry_on
  alarm_name          = "${local.revoke_retry_function_name}-errors"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = local.revoke_retry_function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.revoke_retry_alarm_actions
}

# Scheduler could not deliver to the target (permission, throttling, target missing). Stuck or backlog signal.
# The ScheduleGroup dimension name is an assumption. Verify it on the first real enable.
resource "aws_cloudwatch_metric_alarm" "revoke_retry_scheduler_failed" {
  count               = local.revoke_retry_on
  alarm_name          = "${local.revoke_retry_function_name}-scheduler-failed"
  namespace           = "AWS/Scheduler"
  metric_name         = "InvocationsFailedToBeSentToTargetCount"
  dimensions          = { ScheduleGroup = "default" }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.revoke_retry_alarm_actions
}

# Missed schedule: fewer than 1 invocation in each of 3 consecutive 15-minute windows (45 minutes).
# Missing data counts as breaching, so a schedule that never ran also alarms.
resource "aws_cloudwatch_metric_alarm" "revoke_retry_missed" {
  count               = local.revoke_retry_on
  alarm_name          = "${local.revoke_retry_function_name}-missed-schedule"
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = local.revoke_retry_function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.revoke_retry_alarm_actions
}

output "revoke_retry_role_policy_json" {
  description = "Inline policy of the M-20 retry role (Query pending-revoke-index, UpdateItem revocation table, own log group). Computed in every plan for review."
  value       = jsonencode(local.revoke_retry_role_policy)
}

output "revoke_retry_scheduler_policy_json" {
  description = "Inline policy of the M-20 scheduler role (lambda:InvokeFunction on the retry function ARN only). Computed in every plan for review."
  value       = jsonencode(local.revoke_retry_scheduler_policy)
}

output "revoke_retry_function_arn" {
  description = "ARN of the M-20 retry stub Lambda. Null while revoke_retry_enabled is false."
  value       = try(aws_lambda_function.revoke_retry[0].arn, null)
}
