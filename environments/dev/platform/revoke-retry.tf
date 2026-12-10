# M-20 (RPL-448): 15-minute retry trigger for snapshot revocations (design: platform-v2-auth-contract.md §8.5, §9.6, §9.6.5).
# Everything here is gated by one switch, revoke_retry_enabled (default false). With the default, the plan adds nothing.
#
# Pieces when enabled:
#   1. GSI revoke-retry-index on snapshot_session_revocation (dynamodb-platform.tf).
#   2. OAuth role: dynamodb:Query on that index ARN only (lambda-dynamodb-iam.tf, local.revoke_retry_oauth_statement).
#   3. EventBridge Scheduler, rate(15 minutes), target = snapshot_revoke Lambda. Its own role may only invoke that function.
#   4. snapshot_revoke Lambda, a STUB package (handler/snapshot_revoke.py) that always fails. See the handler comment.
#   5. CloudWatch alarms: Lambda Errors, Scheduler failed-to-target, and missed schedule (no invocations).
#
# No SNS topic is created. The alarms have no actions yet. The Owner decides the notification target.
# The scheduler role has no permissions boundary on purpose: dev-platform-lambda allow-lists only DynamoDB and logs,
# so it would deny lambda:InvokeFunction. The boundary is a ceiling for Lambda execution roles, not for scheduler roles.

variable "revoke_retry_enabled" {
  description = "M-20 (RPL-448): creates the revoke-retry-index GSI, the OAuth Query grant on it, the 15-minute scheduler, the snapshot_revoke stub Lambda and its alarms. False plans nothing. True needs u10_lambda_roles_enabled.snapshot_revoke = true and lambda_permissions_boundary_arn set."
  type        = bool
  default     = false
  validation {
    condition     = !var.revoke_retry_enabled || (var.u10_lambda_roles_enabled.snapshot_revoke && var.lambda_permissions_boundary_arn != null)
    error_message = "revoke_retry_enabled requires u10_lambda_roles_enabled.snapshot_revoke = true and lambda_permissions_boundary_arn set."
  }
}

locals {
  revoke_retry_on = var.revoke_retry_enabled ? 1 : 0

  revoke_retry_function_name = local.u10_lambda_functions.snapshot_revoke
  revoke_retry_function_arn  = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.revoke_retry_function_name}"
  revoke_retry_index_name    = "revoke-retry-index"
  revoke_retry_index_arn     = "${local.u10_snapshot_revocation_arn}/index/${local.revoke_retry_index_name}"

  # Appended to the OAuth policy only when enabled. Query on this one index ARN. No other action is added.
  revoke_retry_oauth_statement = var.revoke_retry_enabled ? [
    {
      Sid      = "RevokeRetryIndexQuery"
      Effect   = "Allow"
      Action   = ["dynamodb:Query"]
      Resource = [local.revoke_retry_index_arn]
    },
  ] : []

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

  # Scheduler role: invoke exactly one function. No logs, no DynamoDB, no other resource.
  revoke_retry_scheduler_policy = {
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeSnapshotRevokeOnly"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [local.revoke_retry_function_arn]
    }]
  }
}

# Stub package. Only read when enabled, so the default plan does not run archive.
data "archive_file" "snapshot_revoke" {
  count       = local.revoke_retry_on
  type        = "zip"
  source_file = "${path.module}/handler/snapshot_revoke.py"
  output_path = "${path.module}/.terraform/snapshot-revoke-handler.zip"
}

resource "aws_lambda_function" "snapshot_revoke" {
  count         = local.revoke_retry_on
  function_name = local.revoke_retry_function_name
  role          = aws_iam_role.u10_lambda["snapshot_revoke"].arn
  runtime       = "python3.12"
  handler       = "snapshot_revoke.handler"
  filename      = one(data.archive_file.snapshot_revoke[*].output_path)
  # Stub, always fails (see handler). Replace with the approved handler package.
  source_code_hash               = one(data.archive_file.snapshot_revoke[*].output_base64sha256)
  timeout                        = 10
  memory_size                    = 128
  reserved_concurrent_executions = 2

  environment {
    variables = {
      SNAPSHOT_REVOCATION_TABLE = aws_dynamodb_table.snapshot_session_revocation.name
      REVOKE_RETRY_INDEX        = local.revoke_retry_index_name
    }
  }

  # No function URL. Design §11 forbids direct calls that bypass the approved entry path.
  tags = var.tags

  depends_on = [aws_iam_role_policy.u10_lambda, aws_cloudwatch_log_group.u10_lambda]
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

# Every 15 minutes. Flexible window OFF so the run time is predictable. A stale event is dropped after 15 minutes.
resource "aws_scheduler_schedule" "revoke_retry" {
  count               = local.revoke_retry_on
  name                = "${local.revoke_retry_function_name}-retry"
  group_name          = "default"
  schedule_expression = "rate(15 minutes)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.snapshot_revoke[0].arn
    role_arn = aws_iam_role.revoke_retry_scheduler[0].arn

    retry_policy {
      maximum_event_age_in_seconds = 900
      maximum_retry_attempts       = 2
    }
  }
}

# Alarms with no actions. No SNS topic exists in this root, and none is created here.
#
# Errors: any failed invocation. The stub fails on purpose, so this alarm is expected to fire until the real handler lands.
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
}

# Scheduler could not deliver to the target (permission, throttling, target missing). Stuck or backlog signal.
# Dimension name ScheduleGroup is an assumption. Verify it on the first real enable.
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
}

output "revoke_retry_scheduler_policy_json" {
  description = "Inline policy of the M-20 scheduler role (lambda:InvokeFunction on the snapshot_revoke ARN only). Computed in every plan for review."
  value       = jsonencode(local.revoke_retry_scheduler_policy)
}

output "revoke_retry_function_arn" {
  description = "ARN of the snapshot_revoke stub Lambda. Null while revoke_retry_enabled is false."
  value       = try(aws_lambda_function.snapshot_revoke[0].arn, null)
}
