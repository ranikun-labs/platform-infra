mock_provider "aws" {
  mock_data "aws_apigatewayv2_apis" {
    defaults = { ids = ["abcde12345"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts" }
  }
}

variables {
  aws_region     = "ap-northeast-2"
  aws_account_id = "111122223333"
  name_prefix    = "example-dev"
}

run "default_creates_nothing" {
  command = plan
  assert {
    condition = sum([
      length(aws_sns_topic.alerts), length(aws_sns_topic_policy.alerts), length(aws_sns_topic_subscription.email),
      length(aws_cloudwatch_metric_alarm.lambda), length(aws_cloudwatch_metric_alarm.lambda_p99),
      length(aws_cloudwatch_metric_alarm.api), length(aws_cloudwatch_metric_alarm.ses),
      length(aws_cloudwatch_metric_alarm.db_idle_connections),
      length(aws_budgets_budget.monthly), length(data.aws_apigatewayv2_apis.devai),
    ]) == 0
    error_message = "With the switch off this root must create and look up nothing."
  }
}

run "email_alone_creates_nothing" {
  command = plan
  variables {
    alert_email = "ops@example.com"
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0 && length(aws_sns_topic.alerts) == 0
    error_message = "An address without the switch must not create anything."
  }
}

# Mocked apply: computed ARNs and the API lookup have values. No AWS call is made.
run "enabled_creates_the_exact_set" {
  command = apply
  variables {
    devai_alarms_enabled      = true
    monthly_budget_usd        = 30
    aurora_cluster_identifier = "dev-shared"
  }
  assert {
    condition = join(",", output.alarm_names) == join(",", [
      "dev-devai-api-api-5xx", "dev-devai-api-api-requests",
      "dev-devai-api-mcp-5xx", "dev-devai-api-mcp-requests",
      "dev-devai-api-oauth-5xx", "dev-devai-api-oauth-requests",
      "dev-devai-db-connections-open",
      "dev-devai-lambda-dev-platform-mcp-resource-duration-p99", "dev-devai-lambda-dev-platform-mcp-resource-errors", "dev-devai-lambda-dev-platform-mcp-resource-throttles",
      "dev-devai-lambda-dev-platform-oauth-duration-p99", "dev-devai-lambda-dev-platform-oauth-errors", "dev-devai-lambda-dev-platform-oauth-throttles",
      "dev-devai-lambda-ranikun-platform-dev-identity-errors", "dev-devai-lambda-ranikun-platform-dev-identity-throttles",
      "dev-devai-ses-bounce-rate", "dev-devai-ses-complaint-rate",
    ])
    error_message = "The alarm set must be exactly these 17 (6 Lambda errors/throttles, 2 Lambda p99 latency (RPL-605), 6 HTTP API, 1 Aurora connections, 2 SES)."
  }
  assert {
    condition = alltrue([for a in aws_cloudwatch_metric_alarm.lambda : (
      a.namespace == "AWS/Lambda" && a.statistic == "Sum" && a.period == 300 && a.treat_missing_data == "notBreaching"
      && a.threshold == (a.metric_name == "Errors" ? 3 : 5) && join(",", keys(a.dimensions)) == "FunctionName"
      && a.alarm_name == "dev-devai-lambda-${a.dimensions["FunctionName"]}-${lower(a.metric_name)}"
    )])
    error_message = "Lambda alarms must use Errors/Throttles per function with the default thresholds."
  }
  assert {
    condition = alltrue([for a in aws_cloudwatch_metric_alarm.api : (
      a.namespace == "AWS/ApiGateway" && contains(["5xx", "Count"], a.metric_name) && a.statistic == "Sum" && a.period == 300
      && a.treat_missing_data == "notBreaching" && join(",", keys(a.dimensions)) == "ApiId,Stage"
      && a.dimensions["ApiId"] == "abcde12345" && a.dimensions["Stage"] == "$default"
      && a.threshold == (a.metric_name == "5xx" ? 5 : 1500) && a.evaluation_periods == (a.metric_name == "5xx" ? 1 : 2)
    )])
    error_message = "HTTP API alarms must use the HTTP API metric names with ApiId and Stage."
  }
  assert {
    condition = join(",", [for k in ["api", "mcp", "oauth"] : data.aws_apigatewayv2_apis.devai[k].name]) == join(",", [
      "example-dev-devai-api-domains", "example-dev-devai-mcp-domains", "example-dev-devai-oauth-domains",
    ])
    error_message = "The APIs must be looked up by the names the platform root gives them."
  }
  assert {
    condition     = alltrue([for a in aws_cloudwatch_metric_alarm.ses : a.namespace == "AWS/SES" && length(coalesce(a.dimensions, {})) == 0 && a.treat_missing_data == "ignore"])
    error_message = "SES alarms must be account-wide and keep their state without data."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.ses["bounce"].metric_name == "Reputation.BounceRate" && aws_cloudwatch_metric_alarm.ses["bounce"].threshold == 0.02
    error_message = "Bounce rate must alarm at 2%."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.ses["complaint"].metric_name == "Reputation.ComplaintRate" && aws_cloudwatch_metric_alarm.ses["complaint"].threshold == 0.001
    error_message = "Complaint rate must alarm at 0.1%."
  }
  assert {
    condition = alltrue([for a in aws_cloudwatch_metric_alarm.db_idle_connections : (
      a.alarm_name == "dev-devai-db-connections-open" && a.namespace == "AWS/RDS" && a.metric_name == "DatabaseConnections"
      && a.statistic == "Minimum" && a.period == 300 && a.evaluation_periods == 72 && a.datapoints_to_alarm == 72
      && a.threshold == 0 && a.comparison_operator == "GreaterThanThreshold" && a.treat_missing_data == "notBreaching"
      && join(",", keys(a.dimensions)) == "DBClusterIdentifier" && a.dimensions["DBClusterIdentifier"] == "dev-shared"
    )])
    error_message = "The DB alarm must be open connections > 0 in all 72 five-minute windows (6 h), Minimum, with missing data not breaching, on the given cluster."
  }
  assert {
    condition = alltrue([for a in concat(values(aws_cloudwatch_metric_alarm.lambda), values(aws_cloudwatch_metric_alarm.lambda_p99), values(aws_cloudwatch_metric_alarm.api), values(aws_cloudwatch_metric_alarm.ses), aws_cloudwatch_metric_alarm.db_idle_connections) : (
      a.actions_enabled && join(",", a.alarm_actions) == aws_sns_topic.alerts[0].arn && join(",", a.ok_actions) == aws_sns_topic.alerts[0].arn
    )])
    error_message = "Every alarm must notify the one topic on alarm and on recovery."
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0
    error_message = "Without alert_email no address may enter Terraform."
  }
  assert {
    condition     = aws_budgets_budget.monthly[0].limit_amount == "30" && aws_budgets_budget.monthly[0].time_unit == "MONTHLY"
    error_message = "The budget must use the given monthly limit."
  }
  assert {
    condition     = join(",", sort([for n in aws_budgets_budget.monthly[0].notification : "${n.notification_type}-${n.threshold}"])) == "ACTUAL-100,ACTUAL-80,FORECASTED-100"
    error_message = "The budget must notify at 80% and 100% spent and 100% forecast."
  }
  assert {
    condition     = aws_budgets_budget.monthly[0].limit_unit == "USD"
    error_message = "The budget limit must be in USD."
  }
  assert {
    condition = alltrue([for n in aws_budgets_budget.monthly[0].notification : (
      n.threshold_type == "PERCENTAGE" && n.comparison_operator == "GREATER_THAN"
    )])
    error_message = "Every budget notification must compare a percentage with GREATER_THAN (AWS Budgets has no at-or-above operator)."
  }
  assert {
    condition = alltrue([for n in aws_budgets_budget.monthly[0].notification : (
      join(",", n.subscriber_sns_topic_arns) == aws_sns_topic.alerts[0].arn && try(length(n.subscriber_email_addresses), 0) == 0
    )])
    error_message = "The budget must notify only the topic, never an address."
  }
  assert {
    condition = (
      aws_budgets_budget.monthly[0].cost_types[0].include_tax && aws_budgets_budget.monthly[0].cost_types[0].include_credit
      && aws_budgets_budget.monthly[0].cost_types[0].include_refund && !aws_budgets_budget.monthly[0].cost_types[0].use_blended
      && !aws_budgets_budget.monthly[0].cost_types[0].use_amortized
    )
    error_message = "The budget must compare the invoice total: tax, credits and refunds included, unblended, not amortized."
  }
  assert {
    condition = length(data.aws_iam_policy_document.alerts[0].statement) == 2 && alltrue([for s in data.aws_iam_policy_document.alerts[0].statement : (
      join(",", s.actions) == "sns:Publish" && alltrue([for p in s.principals : p.type == "Service"])
      && length([for c in s.condition : c if c.variable == "aws:SourceAccount" && join(",", c.values) == "111122223333"]) == 1
      && length([for c in s.condition : c if c.variable == "aws:SourceArn"]) == 1
    )])
    error_message = "Only the two AWS services may publish, and only for this account."
  }
}

run "silenced_alarms_stay_but_do_not_notify" {
  command = plan
  variables {
    devai_alarms_enabled        = true
    alarm_notifications_enabled = false
    monthly_budget_usd          = 30
    aurora_cluster_identifier   = "dev-shared"
  }
  assert {
    condition = length(output.alarm_names) == 17 && alltrue([
      for a in concat(values(aws_cloudwatch_metric_alarm.lambda), values(aws_cloudwatch_metric_alarm.lambda_p99), values(aws_cloudwatch_metric_alarm.api), values(aws_cloudwatch_metric_alarm.ses), aws_cloudwatch_metric_alarm.db_idle_connections) : !a.actions_enabled
    ])
    error_message = "Silencing must keep all 17 alarms and turn off their actions."
  }
}

# RPL-605: the latency alarms are exactly two, for the MCP and OAuth functions, p99 of Duration, 8000 ms, 2 of 3 windows.
run "latency_alarms_exact_two" {
  command = plan
  variables {
    devai_alarms_enabled        = true
    monthly_budget_usd          = 30
    aurora_cluster_identifier   = "dev-shared"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.lambda_p99) == 2 && join(",", sort(keys(aws_cloudwatch_metric_alarm.lambda_p99))) == "dev-platform-mcp-resource-duration-p99,dev-platform-oauth-duration-p99"
    error_message = "Only the MCP and OAuth functions get a p99 latency alarm (login server and document hub are out of scope)."
  }
  assert {
    condition = alltrue([for a in values(aws_cloudwatch_metric_alarm.lambda_p99) : (
      a.namespace == "AWS/Lambda" && a.metric_name == "Duration" && a.extended_statistic == "p99" && a.statistic == null
      && a.period == 300 && a.evaluation_periods == 3 && a.datapoints_to_alarm == 2 && a.threshold == 8000
      && a.comparison_operator == "GreaterThanOrEqualToThreshold" && a.treat_missing_data == "notBreaching"
      && join(",", keys(a.dimensions)) == "FunctionName"
    )])
    error_message = "The p99 alarm must use Duration, extended statistic p99, 5-minute windows, 2 of 3, 8000 ms, missing data not breaching."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.lambda_p99["dev-platform-mcp-resource-duration-p99"].dimensions["FunctionName"] == "dev-platform-mcp-resource" && aws_cloudwatch_metric_alarm.lambda_p99["dev-platform-oauth-duration-p99"].dimensions["FunctionName"] == "dev-platform-oauth"
    error_message = "Each p99 alarm must point at its own function name."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.lambda_p99["dev-platform-mcp-resource-duration-p99"].alarm_name == "dev-devai-lambda-dev-platform-mcp-resource-duration-p99" && aws_cloudwatch_metric_alarm.lambda_p99["dev-platform-oauth-duration-p99"].alarm_name == "dev-devai-lambda-dev-platform-oauth-duration-p99"
    error_message = "The p99 alarm names must follow the existing dev-devai-lambda-<function>-<suffix> pattern."
  }
}

run "latency_threshold_out_of_range_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled             = true
    monthly_budget_usd               = 30
    aurora_cluster_identifier        = "dev-shared"
    lambda_duration_p99_threshold_ms = 500
  }
  expect_failures = [var.lambda_duration_p99_threshold_ms]
}

run "optional_email_subscription" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    monthly_budget_usd        = 30
    aurora_cluster_identifier = "dev-shared"
    alert_email               = "ops@example.com"
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 1 && aws_sns_topic_subscription.email[0].protocol == "email"
    error_message = "alert_email must create one email subscription."
  }
}

run "missing_budget_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    aurora_cluster_identifier = "dev-shared"
  }
  expect_failures = [var.monthly_budget_usd]
}

run "zero_budget_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    aurora_cluster_identifier = "dev-shared"
    monthly_budget_usd        = 0
  }
  expect_failures = [var.monthly_budget_usd]
}

run "negative_budget_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    aurora_cluster_identifier = "dev-shared"
    monthly_budget_usd        = -30
  }
  expect_failures = [var.monthly_budget_usd]
}

run "missing_cluster_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled = true
    monthly_budget_usd   = 30
  }
  expect_failures = [var.aurora_cluster_identifier]
}

run "bad_cluster_identifier_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    monthly_budget_usd        = 30
    aurora_cluster_identifier = "Dev_Shared"
  }
  expect_failures = [var.aurora_cluster_identifier]
}

run "missing_api_is_rejected" {
  command = plan
  variables {
    devai_alarms_enabled      = true
    monthly_budget_usd        = 30
    aurora_cluster_identifier = "dev-shared"
  }
  override_data {
    target = data.aws_apigatewayv2_apis.devai
    values = { ids = [] }
  }
  expect_failures = [data.aws_apigatewayv2_apis.devai]
}
