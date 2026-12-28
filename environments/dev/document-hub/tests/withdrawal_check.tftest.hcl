# RPL-633 withdrawal deadline check. Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  document_hub_enabled                                = true
  aws_account_id                                      = "111122223333"
  max_write_request_units                             = 100
  max_read_request_units                              = 50
  permissions_boundary_arn                            = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub"
  lambda_handler                                      = "example.Handler::handleRequest"
  lambda_s3_bucket                                    = "artifact-bucket"
  lambda_s3_key                                       = "document-hub/app.zip"
  lambda_source_code_hash                             = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency                                = 5
  alarm_topic_arns                                    = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
  withdrawal_check_permissions_boundary_arn           = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-check"
  withdrawal_check_package_s3_bucket                  = "artifact-bucket"
  withdrawal_check_package_s3_key                     = "withdrawal-check/tools.zip"
  withdrawal_check_package_s3_object_version          = "3VersionIdExample"
  withdrawal_check_package_source_code_hash           = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
  withdrawal_check_scheduler_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-check-scheduler"

  # Approved hub settings (RPL-633). The hub is on in most runs here, so the plan needs the full set (limits_env.tftest.hcl).
  environment = {
    PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS  = "https://devai.ranikunlabs.com"
    PLATFORM_DOCUMENT_HUB_MAX_STORAGE_BYTES     = "10485760"
    PLATFORM_DOCUMENT_HUB_MAX_CATEGORIES        = "30"
    PLATFORM_DOCUMENT_HUB_MAX_DOCUMENTS         = "200"
    PLATFORM_DOCUMENT_HUB_MAX_CONTENT_BYTES     = "102400"
    PLATFORM_DOCUMENT_HUB_READS_PER_MINUTE      = "60"
    PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_MINUTE = "20"
    PLATFORM_DOCUMENT_HUB_WEB_WRITES_PER_DAY    = "500"
    PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_MINUTE = "10"
    PLATFORM_DOCUMENT_HUB_AI_CREATES_PER_DAY    = "100"
    PLATFORM_DOCUMENT_HUB_WRITES                = "enabled"
  }
}

# ---- Off: nothing is created, and no output shows a resource.
run "default_off_creates_nothing" {
  command = plan

  variables {
    withdrawal_check_enabled                   = false
    withdrawal_check_permissions_boundary_arn  = null
    withdrawal_check_package_s3_bucket         = null
    withdrawal_check_package_s3_key            = null
    withdrawal_check_package_s3_object_version = null
    withdrawal_check_package_source_code_hash  = null
  }

  assert {
    condition     = output.withdrawal_check_summary == null
    error_message = "Switch off must create no withdrawal check resource."
  }
}

# The schedule switch alone, with the main switch off: still nothing (the schedule needs the function).
run "schedule_switch_alone_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_schedule_enabled]

  variables {
    withdrawal_check_enabled          = false
    withdrawal_check_schedule_enabled = true
  }
}

# ---- Function on, schedule off: function, role, log group and four alarms. No schedule, no missing-run alarm.
run "enabled_without_schedule" {
  command = plan

  variables {
    withdrawal_check_enabled = true
  }

  assert {
    condition     = output.withdrawal_check_summary.function_name == "dev-platform-withdrawal-check" && output.withdrawal_check_summary.runtime == "python3.13" && output.withdrawal_check_summary.handler == "dev_ai_withdrawal_deadline_check.handler"
    error_message = "Function name, runtime and handler must match the tool's file and entry point."
  }
  assert {
    condition     = output.withdrawal_check_summary.reserved_concurrency == 1 && output.withdrawal_check_summary.publish == false && output.withdrawal_check_summary.timeout_seconds == 300 && output.withdrawal_check_summary.memory_mb == 256
    error_message = "Concurrency 1, no published version, 300 s timeout (above the 120 s the tool was sized for), 256 MB."
  }
  assert {
    condition     = output.withdrawal_check_summary.retry_attempts == 0
    error_message = "Automatic retry must be 0."
  }
  assert {
    condition     = output.withdrawal_check_summary.package.bucket == "artifact-bucket" && output.withdrawal_check_summary.package.key == "withdrawal-check/tools.zip" && output.withdrawal_check_summary.package.object_version == "3VersionIdExample" && output.withdrawal_check_summary.package.source_hash == "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
    error_message = "Package must be pinned by bucket, key, object version and hash."
  }
  assert {
    condition     = length(output.withdrawal_check_summary.environment) == 2 && output.withdrawal_check_summary.environment["DEV_AI_ACCOUNT_STATUS_TABLE"] == "dev-platform-account-status" && output.withdrawal_check_summary.environment["DEV_AI_DOCUMENT_HUB_TABLE"] == "dev-platform-document-hub"
    error_message = "Environment must hold only the two table names the tool checks against SSM and its constants."
  }
  assert {
    condition     = output.withdrawal_check_summary.role_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-check" && output.withdrawal_check_summary.log_retention_days == 30 && output.withdrawal_check_summary.log_group == "/aws/lambda/dev-platform-withdrawal-check"
    error_message = "Role must carry its own boundary; the log group must have a retention and the function's name."
  }
  assert {
    condition     = output.withdrawal_check_summary.schedule_name == null && output.withdrawal_check_summary.scheduler_policy == null && length(output.withdrawal_check_summary.alarms) == 4 && !contains(keys(output.withdrawal_check_summary.alarms), "completed-missing")
    error_message = "Without the schedule: no schedule, no scheduler role, and no missing-run alarm."
  }
  assert {
    condition = jsondecode(output.withdrawal_check_summary.read_policy).Statement == [
      { Sid = "AccountStatusScanProjection", Effect = "Allow", Action = ["dynamodb:Scan"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"], Condition = { "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "accountStatus", "withdrawnAt"] }, StringEquals = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }, Null = { "dynamodb:Attributes" = "false" } } },
      { Sid = "DocumentHubDescribe", Effect = "Allow", Action = ["dynamodb:DescribeTable"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"] },
      { Sid = "DocumentHubQueryProjection", Effect = "Allow", Action = ["dynamodb:Query"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"], Condition = { "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }, Null = { "dynamodb:Attributes" = "false" }, StringEquals = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }, "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] } } },
      { Sid = "DevAiGrantStatusTableName", Effect = "Allow", Action = ["ssm:GetParameter"], Resource = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table"] },
    ]
    error_message = "Read grant must be exactly these four statements: no write, no other table, no other parameter."
  }
  assert {
    condition     = jsondecode(output.withdrawal_check_summary.logs_policy).Statement == [{ Sid = "OwnLogGroupOnly", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-withdrawal-check:*"] }]
    error_message = "Log grant must be write access to the own log group only."
  }
  assert {
    condition     = output.withdrawal_check_summary.alarms.errors.metric == "Errors" && output.withdrawal_check_summary.alarms.errors.namespace == "AWS/Lambda" && length(output.withdrawal_check_summary.alarms.errors.dimensions) == 1 && output.withdrawal_check_summary.alarms.errors.dimensions["FunctionName"] == "dev-platform-withdrawal-check" && output.withdrawal_check_summary.alarms.errors.threshold == 1 && output.withdrawal_check_summary.alarms.errors.missing == "notBreaching"
    error_message = "Lambda Errors alarm must watch this function with threshold 1."
  }
  assert {
    condition     = output.withdrawal_check_summary.alarms.overdue.metric == "WithdrawalOverdueAccounts" && output.withdrawal_check_summary.alarms.overdue.namespace == "DevAI/DocumentHub" && output.withdrawal_check_summary.alarms.overdue.statistic == "Maximum" && output.withdrawal_check_summary.alarms.overdue.threshold == 1 && output.withdrawal_check_summary.alarms.overdue.operator == "GreaterThanOrEqualToThreshold" && length(output.withdrawal_check_summary.alarms.overdue.dimensions) == 0
    error_message = "Overdue alarm must match the tool's metric name, namespace and unit (no dimension)."
  }
  assert {
    condition     = output.withdrawal_check_summary.alarms.unreadable.metric == "WithdrawalUnreadableAccounts" && output.withdrawal_check_summary.alarms.unreadable.threshold == 1 && output.withdrawal_check_summary.alarms.due-soon.metric == "WithdrawalDueSoonAccounts"
    error_message = "Unreadable and due-soon alarms must match the tool's metric names."
  }
  assert {
    condition     = alltrue([for a in values(output.withdrawal_check_summary.alarms) : startswith(a.name, "dev-devai-withdrawal-check-") && length(a.actions) == 1 && contains(a.actions, "arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts")])
    error_message = "Every alarm must use the dev-devai- prefix and the shared alert topic."
  }
}

# ---- Schedule on: one run a day, UTC, exact start, no retry, scheduler may invoke this one function, missing-run alarm on.
run "enabled_with_schedule" {
  command = plan

  variables {
    withdrawal_check_enabled          = true
    withdrawal_check_schedule_enabled = true
  }

  assert {
    condition     = output.withdrawal_check_summary.schedule_name == "dev-platform-withdrawal-check-daily" && output.withdrawal_check_summary.schedule_expression == "cron(0 12 * * ? *)" && output.withdrawal_check_summary.schedule_timezone == "UTC" && output.withdrawal_check_summary.schedule_flex_mode == "OFF"
    error_message = "Daily at 12:00 UTC, exact start (flexible window OFF)."
  }
  assert {
    condition     = output.withdrawal_check_summary.schedule_retry == 0
    error_message = "Schedule must not retry."
  }
  assert {
    condition     = jsondecode(output.withdrawal_check_summary.scheduler_policy).Statement == [{ Sid = "InvokeThisFunctionOnly", Effect = "Allow", Action = ["lambda:InvokeFunction"], Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-withdrawal-check"] }]
    error_message = "The scheduler role may invoke this one function and nothing else."
  }
  assert {
    condition     = length(output.withdrawal_check_summary.alarms) == 5 && output.withdrawal_check_summary.alarms["completed-missing"].metric == "WithdrawalCheckCompleted" && output.withdrawal_check_summary.alarms["completed-missing"].missing == "breaching" && output.withdrawal_check_summary.alarms["completed-missing"].statistic == "Sum" && output.withdrawal_check_summary.alarms["completed-missing"].period == 3600 && output.withdrawal_check_summary.alarms["completed-missing"].evaluation_periods == 26 && output.withdrawal_check_summary.alarms["completed-missing"].operator == "LessThanThreshold"
    error_message = "Missing Completed must alarm: Sum below 1 in every hour of 26 hours, missing data counts as breaching."
  }
}

run "schedule_without_scheduler_boundary_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_scheduler_permissions_boundary_arn]

  variables {
    withdrawal_check_enabled                            = true
    withdrawal_check_schedule_enabled                   = true
    withdrawal_check_scheduler_permissions_boundary_arn = null
  }
}

run "scheduler_role_uses_its_own_boundary" {
  command = plan

  variables {
    withdrawal_check_enabled          = true
    withdrawal_check_schedule_enabled = true
  }

  assert {
    condition     = output.withdrawal_check_summary.scheduler_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-check-scheduler" && output.withdrawal_check_summary.role_boundary != output.withdrawal_check_summary.scheduler_boundary
    error_message = "The scheduler role needs its own ceiling, not the function's."
  }
}

# ---- Refused inputs. Each one must fail on its own variable.
run "enabled_without_boundary_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_permissions_boundary_arn]

  variables {
    withdrawal_check_enabled                  = true
    withdrawal_check_permissions_boundary_arn = null
  }
}

run "wildcard_boundary_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_permissions_boundary_arn]

  variables {
    withdrawal_check_enabled                  = true
    withdrawal_check_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/*"
  }
}

run "missing_package_key_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_package_s3_key]

  variables {
    withdrawal_check_enabled        = true
    withdrawal_check_package_s3_key = null
  }
}

run "missing_object_version_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_package_s3_object_version]

  variables {
    withdrawal_check_enabled                   = true
    withdrawal_check_package_s3_object_version = null
  }
}

run "bad_source_hash_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_package_source_code_hash]

  variables {
    withdrawal_check_enabled                  = true
    withdrawal_check_package_source_code_hash = "not-a-hash"
  }
}

run "table_name_other_than_trusted_is_refused" {
  command         = plan
  expect_failures = [var.withdrawal_check_account_status_table]

  variables {
    withdrawal_check_enabled              = true
    withdrawal_check_account_status_table = "bad name with spaces"
  }
}

# ---- No write action anywhere in the grant (the Lambda role has read and log statements only).
run "no_write_action" {
  command = plan

  variables {
    withdrawal_check_enabled          = true
    withdrawal_check_schedule_enabled = true
  }

  assert {
    condition = length(setintersection(
      toset(flatten([for s in jsondecode(output.withdrawal_check_summary.read_policy).Statement : s.Action])),
      toset(["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:BatchWriteItem", "dynamodb:TransactWriteItems", "dynamodb:ConditionCheckItem", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable", "dynamodb:PutItem", "lambda:*", "ssm:PutParameter", "iam:*"])
    )) == 0
    error_message = "The read grant must contain no write, table admin, Lambda or IAM action."
  }
}

# ---- Review (RPL-633, MAJOR): every attribute-limited statement must also refuse a request without a projection.
run "every_attribute_condition_has_null_guard" {
  command = plan

  variables {
    withdrawal_check_enabled          = true
    withdrawal_check_schedule_enabled = true
  }

  assert {
    condition     = length([for s in jsondecode(output.withdrawal_check_summary.read_policy).Statement : s if strcontains(jsonencode(s), "dynamodb:Attributes")]) == 2 && length([for s in jsondecode(output.withdrawal_check_summary.read_policy).Statement : s if strcontains(jsonencode(s), "dynamodb:Attributes") && try(s.Condition.Null["dynamodb:Attributes"], "") != "false"]) == 0
    error_message = "Each dynamodb:Attributes statement needs Null dynamodb:Attributes = false, or a scan or query without a projection passes."
  }
}

# ---- Review (RPL-633, MAJOR): the function cannot be on without the hub table, and without an alert topic.
run "function_refused_without_hub_switch" {
  command         = plan
  expect_failures = [var.withdrawal_check_enabled]

  variables {
    withdrawal_check_enabled = true
    document_hub_enabled     = false
  }
}

run "function_refused_without_alert_topic" {
  command         = plan
  expect_failures = [var.withdrawal_check_enabled, check.alarms_reach_someone]

  variables {
    withdrawal_check_enabled = true
    document_hub_enabled     = true
    alarm_topic_arns         = []
  }
}
