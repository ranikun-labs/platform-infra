# RPL-633 withdrawn-document erase (document hub root). Mock provider, plan only. No AWS call.
# The variables block below is the same setup as withdrawal_check.tftest.hcl (hub and check settings).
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

# ---- Off: nothing is created.
run "erase_default_off_creates_nothing" {
  command = plan

  assert {
    condition     = output.withdrawal_erase_summary == null
    error_message = "Switch off must create no erase resource."
  }
}

# ---- Refusals. Each one must fail the plan.
run "erase_needs_hub" {
  command = plan
  variables {
    document_hub_enabled                       = false
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_enabled]
}

run "erase_needs_alarm_topic" {
  command = plan
  variables {
    alarm_topic_arns                           = []
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_enabled, check.alarms_reach_someone]
}

run "erase_needs_boundary" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = null
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_permissions_boundary_arn]
}

run "erase_needs_package" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = null
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_package_s3_bucket]
}

run "erase_schedule_alone_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled          = false
    withdrawal_erase_schedule_enabled = true
  }
  expect_failures = [var.withdrawal_erase_schedule_enabled]
}

run "erase_schedule_needs_scheduler_boundary" {
  command = plan
  variables {
    withdrawal_erase_enabled                            = true
    withdrawal_erase_schedule_enabled                   = true
    withdrawal_erase_permissions_boundary_arn           = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_scheduler_permissions_boundary_arn = null
    withdrawal_erase_package_s3_bucket                  = "artifact-bucket"
    withdrawal_erase_package_s3_key                     = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version          = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash           = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_scheduler_permissions_boundary_arn]
}

run "erase_mode_must_be_known" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "delete"
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_mode]
}

# ---- Enabled, schedule off: the function, its roles, log group, and three alarms (9 resources with the policies).
run "erase_enabled_preview_schedule_off" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }

  assert {
    condition     = output.withdrawal_erase_summary.function_name == "dev-platform-withdrawal-hub-erase"
    error_message = "Function name must be dev-platform-withdrawal-hub-erase."
  }
  assert {
    condition     = output.withdrawal_erase_summary.handler == "dev_ai_withdrawal_hub_erase.handler" && output.withdrawal_erase_summary.runtime == "python3.13"
    error_message = "Handler and runtime must be dev_ai_withdrawal_hub_erase.handler on python3.13."
  }
  assert {
    condition     = output.withdrawal_erase_summary.memory_mb == 256 && output.withdrawal_erase_summary.timeout_seconds == 900 && output.withdrawal_erase_summary.reserved_concurrency == 1
    error_message = "Memory 256 MB, timeout 900 s, reserved concurrency 1."
  }
  assert {
    condition     = output.withdrawal_erase_summary.retry_attempts == 0 && output.withdrawal_erase_summary.publish == false
    error_message = "Async retry must be 0, no published version."
  }
  assert {
    condition     = output.withdrawal_erase_summary.log_retention_days == 60 && output.withdrawal_erase_summary.log_group == "/aws/lambda/dev-platform-withdrawal-hub-erase"
    error_message = "Log group must keep 60 days."
  }
  assert {
    condition     = output.withdrawal_erase_summary.environment["DEV_AI_HUB_ERASE_MODE"] == "preview" && output.withdrawal_erase_summary.environment["DEV_AI_HUB_ERASE_INCLUDE_LATE"] == "false"
    error_message = "Default must be preview with late erase off."
  }
  assert {
    condition     = output.withdrawal_erase_summary.environment["DEV_AI_ACCOUNT_STATUS_TABLE"] == "dev-platform-account-status" && output.withdrawal_erase_summary.environment["DEV_AI_DOCUMENT_HUB_TABLE"] == "dev-platform-document-hub"
    error_message = "Both table names must be set in the environment."
  }
  assert {
    condition     = length(output.withdrawal_erase_summary.alarms) == 3 && output.withdrawal_erase_summary.schedule_name == null
    error_message = "Schedule off: three alarms (errors, at-risk, mass-withdrawal), no schedule, no completed alarm."
  }
  assert {
    condition     = output.withdrawal_erase_summary.alarms["mass-withdrawal"].threshold == 10 && output.withdrawal_erase_summary.alarms["mass-withdrawal"].operator == "GreaterThanThreshold" && output.withdrawal_erase_summary.alarms["mass-withdrawal"].evaluation_periods == 12 && output.withdrawal_erase_summary.alarms["at-risk"].evaluation_periods == 12
    error_message = "Mass withdrawal alarm: more than 10 in 24 hours."
  }
  assert {
    condition     = output.withdrawal_erase_summary.alarms["at-risk"].metric == "WithdrawalEraseAtRiskAccounts" && output.withdrawal_erase_summary.alarms["at-risk"].namespace == "DevAI/DocumentHub"
    error_message = "At-risk alarm must use DevAI/DocumentHub and WithdrawalEraseAtRiskAccounts."
  }
  assert {
    condition     = !strcontains(output.withdrawal_erase_summary.erase_policy, "PutItem") && !strcontains(output.withdrawal_erase_summary.erase_policy, "BatchWriteItem") && !strcontains(output.withdrawal_erase_summary.erase_policy, "TransactWriteItems")
    error_message = "The erase role must have no insert or batch write action."
  }
  assert {
    condition     = output.withdrawal_erase_summary.role_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    error_message = "Function role must carry the ceiling."
  }
}

# ---- Enabled, schedule on: 4 more resources (scheduler role, its policy, the schedule, the completed alarm).
run "erase_enabled_schedule_on" {
  command = plan
  variables {
    withdrawal_erase_enabled                            = true
    withdrawal_erase_schedule_enabled                   = true
    withdrawal_erase_permissions_boundary_arn           = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_scheduler_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase-scheduler"
    withdrawal_erase_package_s3_bucket                  = "artifact-bucket"
    withdrawal_erase_package_s3_key                     = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version          = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash           = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }

  assert {
    condition     = output.withdrawal_erase_summary.schedule_expression == "cron(0 11 * * ? *)" && output.withdrawal_erase_summary.schedule_timezone == "UTC" && output.withdrawal_erase_summary.schedule_flex_mode == "OFF"
    error_message = "Schedule must be 11:00 UTC daily with no flexible window."
  }
  assert {
    condition     = output.withdrawal_erase_summary.schedule_retry == 0 && output.withdrawal_erase_summary.scheduler_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase-scheduler"
    error_message = "Schedule retry must be 0 and the scheduler carries its ceiling."
  }
  assert {
    condition     = length(output.withdrawal_erase_summary.alarms) == 4 && contains(keys(output.withdrawal_erase_summary.alarms), "completed-missing")
    error_message = "Schedule on: four alarms, including the 26-hour completed alarm."
  }
  assert {
    condition     = output.withdrawal_erase_summary.alarms["completed-missing"].evaluation_periods == 26 && output.withdrawal_erase_summary.alarms["completed-missing"].metric == "WithdrawalEraseCompleted"
    error_message = "Completed alarm: 26 hourly windows on WithdrawalEraseCompleted."
  }
}

# ---- Execute: only the mode variable changes. Resource names and counts stay the same.
run "erase_execute_changes_only_the_mode" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }

  assert {
    condition     = output.withdrawal_erase_summary.environment["DEV_AI_HUB_ERASE_MODE"] == "execute"
    error_message = "Mode must be execute."
  }
  assert {
    condition     = output.withdrawal_erase_summary.alarms == run.erase_enabled_preview_schedule_off.withdrawal_erase_summary.alarms && output.withdrawal_erase_summary.function_name == run.erase_enabled_preview_schedule_off.withdrawal_erase_summary.function_name && output.withdrawal_erase_summary.role_boundary == run.erase_enabled_preview_schedule_off.withdrawal_erase_summary.role_boundary
    error_message = "Execute must not change any resource name compared with preview: that is the zero add, zero delete check."
  }
}

# ---- M8: execute needs an approval number; include_late needs execute and its own approval number.
run "execute_without_approval_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = null
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_execute_approval_id]
}

run "include_late_without_its_own_approval_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = null
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_with_the_execute_number_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = "OWNER-APPROVAL-1"
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_empty_approval_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = ""
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_blank_approval_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = "   "
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_execute_number_with_trailing_space_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = "OWNER-APPROVAL-1 "
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_in_preview_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "preview"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = "OWNER-APPROVAL-2"
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
  expect_failures = [var.withdrawal_erase_include_late_approval_id]
}

run "include_late_with_own_approval_passes" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_mode                      = "execute"
    withdrawal_erase_execute_approval_id       = "OWNER-APPROVAL-1"
    withdrawal_erase_include_late              = true
    withdrawal_erase_include_late_approval_id  = "OWNER-APPROVAL-2"
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }

  assert {
    condition     = output.withdrawal_erase_summary.environment["DEV_AI_HUB_ERASE_INCLUDE_LATE"] == "true" && output.withdrawal_erase_summary.environment["DEV_AI_HUB_ERASE_MODE"] == "execute"
    error_message = "Late erase and execute must both show in the environment when both approvals are given."
  }
}

run "window_start_at_deadline_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
    withdrawal_erase_start_after_hours         = 120
  }
  expect_failures = [var.withdrawal_erase_start_after_hours]
}

run "window_deadline_over_120_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
    withdrawal_erase_deadline_hours            = 121
  }
  expect_failures = [var.withdrawal_erase_deadline_hours]
}

run "window_batch_zero_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
    withdrawal_erase_batch_size                = 0
  }
  expect_failures = [var.withdrawal_erase_batch_size]
}

run "window_batch_eleven_is_refused" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
    withdrawal_erase_batch_size                = 11
  }
  expect_failures = [var.withdrawal_erase_batch_size]
}

run "window_defaults_plan_cleanly" {
  command = plan
  variables {
    withdrawal_erase_enabled                   = true
    withdrawal_erase_permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-withdrawal-hub-erase"
    withdrawal_erase_package_s3_bucket         = "artifact-bucket"
    withdrawal_erase_package_s3_key            = "withdrawal-erase/tools.zip"
    withdrawal_erase_package_s3_object_version = "3VersionIdExample"
    withdrawal_erase_package_source_code_hash  = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC="
  }
}
