mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/ranikun-platform-dev-ecs-wake-lambda" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/ecs-wake/hmac-AbCdEf" }
  }
}

variables {
  aws_region     = "ap-northeast-2"
  aws_account_id = "111122223333"
  cluster_arn    = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/dev-shared"
}

run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_lambda_function.wake) == 0 && length(aws_lambda_function_url.wake) == 0 && length(aws_lambda_permission.wake_url) == 0 && length(aws_lambda_permission.wake_invoke) == 0 && length(aws_iam_role.wake) == 0 && length(aws_iam_role_policy.wake) == 0 && length(aws_secretsmanager_secret.wake) == 0 && length(aws_cloudwatch_log_group.wake) == 0 && length(data.archive_file.wake) == 0
    error_message = "With ecs_wake_enabled = false (default) the wake root must create nothing and read no handler archive."
  }
  assert {
    condition     = output.function_url == null && output.function_name == null && output.secret_name == null
    error_message = "Disabled wake root must expose no endpoint or secret name."
  }
}

run "enabled_contract" {
  # Apply against the mock provider so the secret ARN (unknown at plan) resolves; still no real AWS calls.
  command = apply

  variables {
    ecs_wake_enabled         = true
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-ecs-wake-lambda"
  }

  # Allow-list: gateway and core always; exactly one product target per request.
  assert {
    condition     = output.wake_services.always == { gateway = "ranikun-platform-dev-gateway", core = "ranikun-platform-dev-core" } && output.wake_services.targets == { carelog = "ranikun-carelog-dev-api", finance = "ranikun-finance-dev-api" }
    error_message = "The allow-list must be exactly gateway, core, carelog and finance (DEV)."
  }
  assert {
    condition     = jsondecode(aws_lambda_function.wake[0].environment[0].variables.WAKE_TARGETS) == { carelog = "ranikun-carelog-dev-api", finance = "ranikun-finance-dev-api" } && toset(jsondecode(aws_lambda_function.wake[0].environment[0].variables.WAKE_ALWAYS)) == toset(["ranikun-platform-dev-gateway", "ranikun-platform-dev-core"])
    error_message = "Lambda environment must carry the same allow-list as the outputs."
  }

  # Lambda shape and abuse cap.
  assert {
    condition     = aws_lambda_function.wake[0].runtime == "python3.12" && aws_lambda_function.wake[0].handler == "wake.handler" && aws_lambda_function.wake[0].reserved_concurrent_executions == 2
    error_message = "Wake Lambda must be python3.12 with reserved concurrency 2."
  }

  # Function URL is auth NONE, and the only public grant is the URL invoke gated by the HMAC check.
  assert {
    condition     = aws_lambda_function_url.wake[0].authorization_type == "NONE"
    error_message = "Function URL must use auth NONE (HMAC is the gate)."
  }
  assert {
    condition     = aws_lambda_permission.wake_url[0].action == "lambda:InvokeFunctionUrl" && aws_lambda_permission.wake_url[0].principal == "*" && aws_lambda_permission.wake_url[0].function_url_auth_type == "NONE"
    error_message = "The public URL grant must be lambda:InvokeFunctionUrl with function_url_auth_type NONE, and nothing broader."
  }
  # New function URLs also need InvokeFunction, scoped to invocations through the URL only.
  assert {
    condition     = aws_lambda_permission.wake_invoke[0].action == "lambda:InvokeFunction" && aws_lambda_permission.wake_invoke[0].principal == "*" && aws_lambda_permission.wake_invoke[0].invoked_via_function_url == true
    error_message = "The InvokeFunction grant must be lambda:InvokeFunction with invoked_via_function_url = true (condition lambda:InvokedViaFunctionUrl), and nothing broader."
  }
  assert {
    condition     = aws_lambda_permission.wake_invoke[0].function_url_auth_type == null
    error_message = "The InvokeFunction grant must not carry function_url_auth_type."
  }

  # Secret: name only, the value is never managed here.
  assert {
    condition     = aws_secretsmanager_secret.wake[0].name == "ranikun/dev/ecs-wake/hmac"
    error_message = "The HMAC secret name must be ranikun/dev/ecs-wake/hmac."
  }

  # Role: bounded by the exact boundary, trusted by Lambda only.
  assert {
    condition     = aws_iam_role.wake[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-ecs-wake-lambda"
    error_message = "The wake role must carry the exact dev-boundary policy ARN."
  }

  # IAM: exact resources. Four services, one secret, one log group. No wildcard anywhere (any form, not only "*").
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.wake[0].statement : s.sid == "LogsOwnGroupOnly" ? (length(s.resources) == 1 && alltrue([for r in s.resources : endswith(r, ":log-group:/aws/lambda/ranikun-platform-dev-ecs-wake:*")])) : !anytrue([for r in s.resources : strcontains(r, "*")])])
    error_message = "No wake policy statement may use a wildcard resource (any form). The only wildcard allowed is the own log group's stream suffix (:*)."
  }
  assert {
    condition = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "DescribeWakeServices" && toset(s.actions) == toset(["ecs:DescribeServices"]) && toset(s.resources) == toset([
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-platform-dev-gateway",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-platform-dev-core",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-carelog-dev-api",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-finance-dev-api",
    ])]) == 1
    error_message = "DescribeServices must name exactly the four wake services in dev-shared."
  }
  assert {
    condition = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "StartWakeServices" && toset(s.actions) == toset(["ecs:UpdateService"]) && toset(s.resources) == toset([
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-platform-dev-gateway",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-platform-dev-core",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-carelog-dev-api",
      "arn:aws:ecs:ap-northeast-2:111122223333:service/dev-shared/ranikun-finance-dev-api",
    ])]) == 1
    error_message = "UpdateService must name exactly the four wake services and no other action."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "ReadHmacSecretOnly" && toset(s.actions) == toset(["secretsmanager:GetSecretValue"]) && length(s.resources) == 1]) == 1
    error_message = "The role may read exactly one secret: the HMAC key."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "LogsOwnGroupOnly" && length(s.resources) == 1 && alltrue([for r in s.resources : endswith(r, ":log-group:/aws/lambda/ranikun-platform-dev-ecs-wake:*")])]) == 1
    error_message = "Log writes must be limited to the function's own log group."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.wake[0].statement) == 4
    error_message = "The wake policy must contain exactly four statements; add a reviewed statement deliberately."
  }
}

run "enabled_without_boundary_plans" {
  command = plan

  variables {
    ecs_wake_enabled = true
  }

  assert {
    condition     = aws_iam_role.wake[0].permissions_boundary == null
    error_message = "With no boundary configured the wake role must carry no permissions boundary."
  }

  assert {
    condition     = length(aws_lambda_function.wake) == 1 && aws_lambda_function.wake[0].reserved_concurrent_executions == 2
    error_message = "The wake Lambda must keep reserved concurrency 2 without a boundary."
  }
}

run "rejects_wildcard_boundary" {
  command = plan

  variables {
    ecs_wake_enabled         = true
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/*"
  }

  expect_failures = [var.permissions_boundary_arn]
}

run "rejects_boundary_outside_dev_path" {
  command = plan

  variables {
    ecs_wake_enabled         = true
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/prod/ranikun-platform-dev-ecs-wake-lambda"
  }

  expect_failures = [var.permissions_boundary_arn]
}

run "rejects_non_shared_cluster" {
  command = plan

  variables {
    cluster_arn = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/prod-shared"
  }

  expect_failures = [var.cluster_arn]
}

# Key source switch (RPL-636 step 6). Default stays on Secrets Manager with no new env or grants.
run "default_source_is_secrets_manager_only" {
  command = apply

  variables {
    ecs_wake_enabled         = true
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-ecs-wake-lambda"
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.wake[0].environment[0].variables), "WAKE_HMAC_SOURCE") && !contains(keys(aws_lambda_function.wake[0].environment[0].variables), "WAKE_SSM_PARAMETER_NAME") && aws_lambda_function.wake[0].environment[0].variables.WAKE_SECRET_ID == "ranikun/dev/ecs-wake/hmac"
    error_message = "Default plan must not add SSM env keys; the Lambda keeps WAKE_SECRET_ID as before."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "ReadHmacSecretOnly"]) == 1 && length([for s in data.aws_iam_policy_document.wake[0].statement : s if startswith(s.sid, "ReadWakeSsm") || startswith(s.sid, "DecryptWakeSsm")]) == 0
    error_message = "Default plan must keep the Secrets Manager read and must not grant any SSM read or decrypt."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.wake[0].statement) == 4
    error_message = "Default plan must keep the four existing wake statements."
  }
}

run "ssm_source_reads_one_exact_parameter" {
  command = apply

  variables {
    ecs_wake_enabled         = true
    hmac_secret_source       = "ssm"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-ecs-wake-lambda"
  }

  assert {
    condition     = aws_lambda_function.wake[0].environment[0].variables.WAKE_HMAC_SOURCE == "ssm" && aws_lambda_function.wake[0].environment[0].variables.WAKE_SSM_PARAMETER_NAME == "/ranikun/dev/ecs-wake/hmac" && !contains(keys(aws_lambda_function.wake[0].environment[0].variables), "WAKE_SECRET_ID")
    error_message = "SSM source must set the exact parameter name and only that store."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "ReadWakeSsmParameterOnly" && toset(s.actions) == toset(["ssm:GetParameter"]) && toset(s.resources) == toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/ecs-wake/hmac"])]) == 1
    error_message = "SSM read must be GetParameter on the one exact parameter ARN."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "DecryptWakeSsmKeyViaSsm" && toset(s.actions) == toset(["kms:Decrypt"]) && length([for c in s.condition : c.variable if c.variable == "kms:ViaService" && contains(c.values, "ssm.ap-northeast-2.amazonaws.com")]) == 1 && length([for c in s.condition : c.variable if c.variable == "kms:EncryptionContext:PARAMETER_ARN" && contains(c.values, "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/ecs-wake/hmac")]) == 1]) == 1
    error_message = "KMS decrypt for SSM must be limited by ViaService=ssm and the exact parameter ARN in the encryption context."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.wake[0].statement : s if s.sid == "ReadHmacSecretOnly"]) == 0
    error_message = "SSM source must drop the Secrets Manager read grant (one store per source)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.wake[0].statement) == 5
    error_message = "SSM source policy must hold the four base statements plus the SSM read and decrypt."
  }
  # Every wildcard is rejected (any form). The one exception is the KMS grant, which must be exactly key/* and
  # carry both conditions: ViaService=ssm and the encryption context PARAMETER_ARN.
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.wake[0].statement : s.sid == "DecryptWakeSsmKeyViaSsm" ? (toset(s.resources) == toset(["arn:aws:kms:ap-northeast-2:111122223333:key/*"]) && length(s.condition) == 2) : s.sid == "LogsOwnGroupOnly" ? (length(s.resources) == 1 && alltrue([for r in s.resources : endswith(r, ":log-group:/aws/lambda/ranikun-platform-dev-ecs-wake:*")])) : !anytrue([for r in s.resources : strcontains(r, "*")])])
    error_message = "Only the SSM KMS decrypt (key/* with ViaService and PARAMETER_ARN conditions) and the own log group stream suffix may carry a wildcard. Every other statement must have no wildcard."
  }
  # The Secrets Manager secret is kept on purpose: switching the source never deletes it.
  assert {
    condition     = length(aws_secretsmanager_secret.wake) == 1 && aws_secretsmanager_secret.wake[0].name == "ranikun/dev/ecs-wake/hmac"
    error_message = "Switching to SSM must keep the existing Secrets Manager secret resource (deletion needs a separate Owner approval)."
  }
}

run "rejects_unknown_key_source" {
  command = plan

  variables {
    ecs_wake_enabled   = true
    hmac_secret_source = "file"
  }

  expect_failures = [var.hmac_secret_source]
}
