# RPL-450: tells the operator about DevAI server errors, request floods and cost growth. Default off: plans nothing.
# Runbook: docs/runbooks/dev-devai-alarms.md
#
# Metric names and dimensions, from the AWS guides:
#   HTTP API  AWS/ApiGateway  5xx, Count (REST APIs use other names)                ApiId + Stage
#   Lambda    AWS/Lambda      Errors, Throttles (view with Sum)                     FunctionName
#   SES       AWS/SES         Reputation.BounceRate, Reputation.ComplaintRate       none (account-wide)

locals {
  functions = var.devai_alarms_enabled ? toset([
    "ranikun-platform-dev-identity",
    "dev-platform-oauth",
    "dev-platform-mcp-resource",
  ]) : toset([])

  # Names given by environments/dev/platform (devai-api-domains.tf, devai-mcp-domain.tf).
  apis = { for key, name in {
    oauth = "${var.name_prefix}-devai-oauth-domains"
    api   = "${var.name_prefix}-devai-api-domains"
    mcp   = "${var.name_prefix}-devai-mcp-domains"
  } : key => name if var.devai_alarms_enabled }

  lambda_alarms = merge([
    for name in local.functions : {
      "${name}-errors"    = { function = name, metric = "Errors", threshold = var.lambda_errors_threshold }
      "${name}-throttles" = { function = name, metric = "Throttles", threshold = var.lambda_throttles_threshold }
    }
  ]...)

  # RPL-605: latency alarms for the public OAuth and MCP functions only (not the login server or the document hub).
  lambda_p99_alarms = var.devai_alarms_enabled ? {
    "dev-platform-mcp-resource-duration-p99" = { function = "dev-platform-mcp-resource", threshold = var.lambda_duration_p99_threshold_ms }
    "dev-platform-oauth-duration-p99"        = { function = "dev-platform-oauth", threshold = var.lambda_duration_p99_threshold_ms }
  } : {}

  # Requests need two periods in a row so a short burst does not alert. 4xx has no alarm of its own: unauthenticated MCP
  # calls answer 401 by design, and a flood of 4xx also raises Count.
  api_alarms = merge([
    for key in keys(local.apis) : {
      "${key}-5xx"      = { api = key, metric = "5xx", threshold = var.api_5xx_threshold, periods = 1 }
      "${key}-requests" = { api = key, metric = "Count", threshold = var.api_requests_threshold, periods = 2 }
    }
  ]...)

  ses_alarms = { for key, alarm in {
    bounce    = { metric = "Reputation.BounceRate", threshold = var.ses_bounce_rate_threshold }
    complaint = { metric = "Reputation.ComplaintRate", threshold = var.ses_complaint_rate_threshold }
  } : key => alarm if var.devai_alarms_enabled }

  topic_arns = aws_sns_topic.alerts[*].arn
}

# Lookup by name: a wrong or stale API ID would produce an alarm that never has data and never fires.
data "aws_apigatewayv2_apis" "devai" {
  for_each      = local.apis
  name          = each.value
  protocol_type = "HTTP"

  lifecycle {
    postcondition {
      condition     = length(self.ids) == 1
      error_message = "Expected exactly one HTTP API with this name. Create the platform domains first and check name_prefix."
    }
  }
}

# Not encrypted with a KMS key: AWS Budgets needs extra key permissions to publish to an encrypted topic.
# Messages carry metric names and amounts, no user data.
resource "aws_sns_topic" "alerts" {
  count = var.devai_alarms_enabled ? 1 : 0
  name  = "dev-devai-alerts"
}

data "aws_iam_policy_document" "alerts" {
  count = var.devai_alarms_enabled ? 1 : 0

  statement {
    sid       = "CloudWatchAlarmsPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts[0].arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.aws_account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:cloudwatch:${var.aws_region}:${var.aws_account_id}:alarm:dev-devai-*"]
    }
  }

  statement {
    sid       = "BudgetsPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts[0].arn]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.aws_account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:budgets::${var.aws_account_id}:*"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  count  = var.devai_alarms_enabled ? 1 : 0
  arn    = aws_sns_topic.alerts[0].arn
  policy = data.aws_iam_policy_document.alerts[0].json
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.devai_alarms_enabled && nonsensitive(var.alert_email != null) ? 1 : 0
  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "lambda" {
  for_each = local.lambda_alarms

  alarm_name          = "dev-devai-lambda-${each.key}"
  alarm_description   = "Lambda ${each.value.function} ${each.value.metric}. See docs/runbooks/dev-devai-alarms.md."
  namespace           = "AWS/Lambda"
  metric_name         = each.value.metric
  dimensions          = { FunctionName = each.value.function }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching" # No calls means no data. That is normal, not a failure.
  actions_enabled     = var.alarm_notifications_enabled
  alarm_actions       = local.topic_arns
  ok_actions          = local.topic_arns
}

# RPL-605: p99 Duration for the public OAuth and MCP functions. Lambda has no Duration statistic in the 'Sum' form above,
# so this uses an extended statistic. Two of three 5-minute windows must reach the threshold (a single slow call does not alert).
# Missing data is normal (no calls). The login server and the document hub are out of scope for this alarm.
resource "aws_cloudwatch_metric_alarm" "lambda_p99" {
  for_each = local.lambda_p99_alarms

  alarm_name          = "dev-devai-lambda-${each.key}"
  alarm_description   = "Lambda ${each.value.function} Duration p99. See docs/runbooks/dev-devai-alarms.md."
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  dimensions          = { FunctionName = each.value.function }
  extended_statistic  = "p99"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  actions_enabled     = var.alarm_notifications_enabled
  alarm_actions       = local.topic_arns
  ok_actions          = local.topic_arns
}

resource "aws_cloudwatch_metric_alarm" "api" {
  for_each = local.api_alarms

  alarm_name          = "dev-devai-api-${each.key}"
  alarm_description   = "HTTP API ${local.apis[each.value.api]} ${each.value.metric}. See docs/runbooks/dev-devai-alarms.md."
  namespace           = "AWS/ApiGateway"
  metric_name         = each.value.metric
  dimensions          = { ApiId = one(data.aws_apigatewayv2_apis.devai[each.value.api].ids), Stage = "$default" }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching" # No calls means no data. That is normal, not a failure.
  actions_enabled     = var.alarm_notifications_enabled
  alarm_actions       = local.topic_arns
  ok_actions          = local.topic_arns
}

resource "aws_cloudwatch_metric_alarm" "ses" {
  for_each = local.ses_alarms

  alarm_name          = "dev-devai-ses-${each.key}-rate"
  alarm_description   = "SES account ${each.value.metric}. See docs/runbooks/dev-devai-alarms.md."
  namespace           = "AWS/SES"
  metric_name         = each.value.metric
  statistic           = "Maximum"
  period              = 3600
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "ignore" # SES guide: keep the last state. The rate does not recover because mail stopped.
  actions_enabled     = var.alarm_notifications_enabled
  alarm_actions       = local.topic_arns
  ok_actions          = local.topic_arns
}

# Aurora cluster (shared DEV database) with at least one open connection in every 5-minute window for 6 hours.
# Minimum, not Average: one client connected for the whole window keeps the database awake. A short session does not.
# 72 x 300 s = 6 h, far below the 1440-datapoint limit of one alarm. Missing data is "not breaching": a paused or
# stopped cluster has no points, and no points must not count as 72 breaching points. All 72 must breach (datapoints_to_alarm).
# Alarm only. It does not pause, delete or resize anything.
resource "aws_cloudwatch_metric_alarm" "db_idle_connections" {
  count = var.devai_alarms_enabled ? 1 : 0

  alarm_name          = "dev-devai-db-connections-open"
  alarm_description   = "Aurora cluster has had a DB connection open for 6 hours. Long-lived connections keep the database from scaling to zero. See docs/runbooks/dev-devai-alarms.md."
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = { DBClusterIdentifier = var.aurora_cluster_identifier }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 72
  datapoints_to_alarm = 72
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  actions_enabled     = var.alarm_notifications_enabled
  alarm_actions       = local.topic_arns
  ok_actions          = local.topic_arns
}

# Whole DEV account, not only DevAI. It reports spend; it does not stop anything.
resource "aws_budgets_budget" "monthly" {
  count = var.devai_alarms_enabled ? 1 : 0

  name         = "dev-devai-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Explicit, not provider defaults: the invoice total. Credits and refunds reduce it, tax and support are in it,
  # and it is unblended and not amortized. Matching the AWS console value is not checked here (UNKNOWN until read in the console).
  cost_types {
    include_credit             = true
    include_discount           = true
    include_other_subscription = true
    include_recurring          = true
    include_refund             = true
    include_subscription       = true
    include_support            = true
    include_tax                = true
    include_upfront            = true
    use_amortized              = false
    use_blended                = false
  }

  dynamic "notification" {
    # 80% spent: time to look. 100% forecast: the month is heading over. 100% spent: over.
    for_each = {
      actual_80    = { type = "ACTUAL", percent = 80 }
      actual_100   = { type = "ACTUAL", percent = 100 }
      forecast_100 = { type = "FORECASTED", percent = 100 }
    }
    content {
      notification_type         = notification.value.type
      threshold                 = notification.value.percent
      threshold_type            = "PERCENTAGE"
      comparison_operator       = "GREATER_THAN"
      subscriber_sns_topic_arns = local.topic_arns
    }
  }

  # The topic must already allow budgets.amazonaws.com to publish.
  depends_on = [aws_sns_topic_policy.alerts]
}
