# RPL-633 document hub contract. Mock provider, plan only (prevent_destroy blocks a mock teardown). No AWS call.
mock_provider "aws" {}

variables {
  aws_account_id           = "111122223333"
  max_write_request_units  = 100
  max_read_request_units   = 50
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/document-hub-test"
  lambda_handler           = "example.Handler::handleRequest"
  lambda_s3_bucket         = "artifact-bucket"
  lambda_s3_key            = "document-hub/app.zip"
  lambda_source_code_hash  = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  reserved_concurrency     = 5
  alarm_topic_arns         = ["arn:aws:sns:ap-northeast-2:111122223333:dev-devai-alerts"]
  # Approved hub settings (RPL-633). Required by the plan once document_hub_enabled is true. Full set: limits_env.tftest.hcl.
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

run "default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_dynamodb_table.document_hub) + length(aws_iam_role.document_hub) + length(aws_iam_role_policy.table) + length(aws_iam_role_policy.logs) + length(aws_cloudwatch_log_group.document_hub) + length(aws_lambda_function.document_hub) + length(aws_lambda_alias.document_hub) + length(aws_cloudwatch_metric_alarm.table) + length(aws_cloudwatch_metric_alarm.function) == 0
    error_message = "Both switches off must create nothing."
  }
}

run "function_switch_alone_creates_nothing" {
  command = plan

  variables {
    document_hub_function_enabled = true
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) + length(aws_iam_role.document_hub) + length(aws_iam_role_policy.table) + length(aws_iam_role_policy.logs) + length(aws_cloudwatch_log_group.document_hub) + length(aws_lambda_function.document_hub) + length(aws_lambda_alias.document_hub) + length(aws_cloudwatch_metric_alarm.table) + length(aws_cloudwatch_metric_alarm.function) == 0
    error_message = "The master switch must win over the function switch."
  }
}

run "table_only" {
  command = plan

  # The table must not need any function value.
  variables {
    document_hub_enabled     = true
    permissions_boundary_arn = null
    lambda_handler           = null
    lambda_s3_bucket         = null
    lambda_s3_key            = null
    lambda_source_code_hash  = null
    reserved_concurrency     = null
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1 && length(aws_cloudwatch_metric_alarm.table) == 4
    error_message = "The master switch creates one table and its four alarms."
  }
  assert {
    condition     = length(aws_iam_role.document_hub) + length(aws_iam_role_policy.table) + length(aws_iam_role_policy.logs) + length(aws_cloudwatch_log_group.document_hub) + length(aws_lambda_function.document_hub) + length(aws_lambda_alias.document_hub) + length(aws_cloudwatch_metric_alarm.function) == 0
    error_message = "The table alone must not create a role or a function."
  }
  assert {
    condition     = aws_dynamodb_table.document_hub[0].name == "dev-platform-document-hub" && aws_dynamodb_table.document_hub[0].hash_key == "pk" && aws_dynamodb_table.document_hub[0].range_key == "sk" && alltrue([for a in aws_dynamodb_table.document_hub[0].attribute : a.type == "S"]) && length(aws_dynamodb_table.document_hub[0].global_secondary_index) == 0
    error_message = "Table must use string keys pk and sk, without an index."
  }
  assert {
    condition     = aws_dynamodb_table.document_hub[0].billing_mode == "PAY_PER_REQUEST" && aws_dynamodb_table.document_hub[0].on_demand_throughput[0].max_write_request_units == 100 && aws_dynamodb_table.document_hub[0].on_demand_throughput[0].max_read_request_units == 50
    error_message = "Table must be on demand with both ceilings."
  }
  assert {
    condition     = aws_dynamodb_table.document_hub[0].deletion_protection_enabled && aws_dynamodb_table.document_hub[0].point_in_time_recovery[0].enabled && aws_dynamodb_table.document_hub[0].point_in_time_recovery[0].recovery_period_in_days == 35 && aws_dynamodb_table.document_hub[0].ttl[0].enabled && aws_dynamodb_table.document_hub[0].ttl[0].attribute_name == "ttl"
    error_message = "Table needs deletion protection, point-in-time recovery and TTL on ttl."
  }
  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1 && !strcontains(file("main.tf"), "server_side_encryption {") && strcontains(file("main.tf"), "prevent_destroy = true")
    error_message = "Table must keep the AWS-owned key and prevent_destroy."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.table["write-usage"].threshold == 15000 && alltrue([for a in aws_cloudwatch_metric_alarm.table : startswith(a.alarm_name, "dev-devai-") && a.dimensions["TableName"] == "dev-platform-document-hub" && length(a.alarm_actions) == 1])
    error_message = "Table alarms must watch this table, notify the topic, and use the name prefix the topic accepts."
  }
  assert {
    condition     = output.table_name == "dev-platform-document-hub" && output.function_name == null && length(output.alias_arns) == 0
    error_message = "Outputs must show the table only."
  }
}

run "table_and_function" {
  command = plan

  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    mcp_alias_version             = "3"
  }

  assert {
    condition     = length(aws_dynamodb_table.document_hub) == 1 && length(aws_iam_role.document_hub) == 1 && length(aws_lambda_function.document_hub) == 1 && length(aws_cloudwatch_log_group.document_hub) == 1 && toset(keys(aws_cloudwatch_metric_alarm.function)) == toset(["errors", "throttles"])
    error_message = "Both switches create the table, role, function, log group and two function alarms."
  }
  assert {
    condition     = toset(keys(aws_lambda_alias.document_hub)) == toset(["web", "mcp"]) && aws_lambda_alias.document_hub["mcp"].function_version == "3"
    error_message = "Aliases must be exactly web and mcp, each with its own version."
  }
  assert {
    condition     = aws_lambda_function.document_hub[0].runtime == "java21" && aws_lambda_function.document_hub[0].publish && aws_lambda_function.document_hub[0].reserved_concurrent_executions == 5 && aws_lambda_function.document_hub[0].snap_start[0].apply_on == "None" && length(aws_lambda_function.document_hub[0].vpc_config) == 0
    error_message = "Function must publish versions, keep the cap, and stay outside a VPC with SnapStart off."
  }
  assert {
    condition     = aws_iam_role.document_hub[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/document-hub-test" && jsondecode(aws_iam_role.document_hub[0].assume_role_policy).Statement[0].Principal == { Service = "lambda.amazonaws.com" }
    error_message = "Role must carry the boundary and trust only Lambda."
  }
  # Exact equality: any added action (Scan, batch write, table change), resource, index or statement fails here.
  assert {
    condition     = jsondecode(aws_iam_role_policy.table[0].policy).Statement == [{ Sid = "DocumentHubTableItems", Effect = "Allow", Action = ["dynamodb:BatchGetItem", "dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"] }]
    error_message = "Table grant must be exactly the seven item actions on this one table."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.logs[0].policy).Statement == [{ Sid = "OwnLogGroupOnly", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-document-hub:*"] }]
    error_message = "Log grant must be exactly write access to the own log group."
  }
  # The role has these two policies and nothing else, and nothing here lets a caller in. The fourth IAM resource is the Identity
  # invoke policy, off in this run (exact content: identity_invoke.tftest.hcl).
  assert {
    condition     = length(aws_iam_role.document_hub) == 1 && length(aws_iam_role_policy.identity_invoke) == 0 && length(regexall("resource \"aws_iam_", join("", [for f in fileset(".", "*.tf") : file(f)]))) == 4 && length(regexall("aws_(apigateway|lambda_permission|lambda_function_url)", join("", [for f in fileset(".", "*.tf") : file(f)]))) == 0
    error_message = "Only one role and two inline policies; no public route, function URL or invoke permission."
  }
  assert {
    condition     = aws_cloudwatch_log_group.document_hub[0].retention_in_days == 30 && aws_cloudwatch_log_group.document_hub[0].name == "/aws/lambda/${aws_lambda_function.document_hub[0].function_name}"
    error_message = "The function's log group must have a retention."
  }
  assert {
    condition = alltrue([for t in concat(
      [aws_dynamodb_table.document_hub[0].tags, aws_iam_role.document_hub[0].tags, aws_lambda_function.document_hub[0].tags, aws_cloudwatch_log_group.document_hub[0].tags],
      [for a in aws_cloudwatch_metric_alarm.table : a.tags], [for a in aws_cloudwatch_metric_alarm.function : a.tags]
    ) : t["Service"] == "document-hub" && t["Environment"] == "dev"])
    error_message = "Every taggable resource needs the cost tags."
  }
}

run "zero_concurrency_stops_the_hub" {
  command = plan
  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    reserved_concurrency          = 0
  }
  assert {
    condition     = aws_lambda_function.document_hub[0].reserved_concurrent_executions == 0 && length(aws_dynamodb_table.document_hub) == 1
    error_message = "Zero must stop the function and keep the table."
  }
}

run "table_needs_ceilings" {
  command = plan
  variables {
    document_hub_enabled    = true
    max_write_request_units = null
  }
  expect_failures = [aws_dynamodb_table.document_hub]
}

run "rejects_unlimited_ceilings" {
  command = plan
  variables {
    max_write_request_units = -1
    max_read_request_units  = -1
    reserved_concurrency    = -1
  }
  expect_failures = [var.max_write_request_units, var.max_read_request_units, var.reserved_concurrency]
}

run "function_needs_boundary" {
  command = plan
  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    permissions_boundary_arn      = null
  }
  expect_failures = [aws_iam_role.document_hub]
}

run "function_needs_build" {
  command = plan
  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    lambda_s3_key                 = null
  }
  expect_failures = [aws_lambda_function.document_hub]
}

run "function_needs_concurrency" {
  command = plan
  variables {
    document_hub_enabled          = true
    document_hub_function_enabled = true
    reserved_concurrency          = null
  }
  expect_failures = [aws_lambda_function.document_hub]
}

run "rejects_loose_values" {
  command = plan
  variables {
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/*"
    alarm_topic_arns         = ["arn:aws:sns:ap-northeast-2:111122223333:*"]
    environment              = { HUB_API_KEY = "x" }
  }
  expect_failures = [var.permissions_boundary_arn, var.alarm_topic_arns, var.environment]
}

run "warns_when_alarms_reach_nobody" {
  command = plan
  variables {
    document_hub_enabled = true
    alarm_topic_arns     = []
  }
  expect_failures = [check.alarms_reach_someone]
}
