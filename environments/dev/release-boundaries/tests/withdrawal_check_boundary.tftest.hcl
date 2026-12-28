# RPL-633 withdrawal check ceilings. Mock provider, plan only. No AWS call.
# The statement literals below are the same text as in environments/dev/document-hub/tests/withdrawal_check.tftest.hcl (the role
# policy). Changing one side alone fails one of the two suites: that is the drift check.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

# The eight release boundaries are import blocks, which a mock provider cannot import.
override_resource {
  target = aws_iam_policy.publish["carelog"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["carelog"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["finance"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["finance"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["core"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["core"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["gateway"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["gateway"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy" }
}

variables {
  aws_account_id        = "111122223333"
  db_cluster_identifier = "dev-shared-aurora"
}

run "default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_policy.withdrawal_check) == 0 && length(aws_iam_policy.withdrawal_check_scheduler) == 0 && output.withdrawal_check_boundary_arn == null && output.withdrawal_check_scheduler_boundary_arn == null
    error_message = "Both switches off must create no withdrawal check boundary."
  }
}

run "function_boundary_exact" {
  command = plan

  variables {
    withdrawal_check_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.withdrawal_check[0].name == "dev-platform-withdrawal-check" && aws_iam_policy.withdrawal_check[0].path == "/dev-boundary/"
    error_message = "Name and path must be /dev-boundary/dev-platform-withdrawal-check."
  }
  assert {
    condition = jsondecode(aws_iam_policy.withdrawal_check[0].policy).Statement == [
      { Sid = "AccountStatusScanProjection", Effect = "Allow", Action = ["dynamodb:Scan"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"], Condition = { "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "accountStatus", "withdrawnAt"] }, StringEquals = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }, Null = { "dynamodb:Attributes" = "false" } } },
      { Sid = "DocumentHubDescribe", Effect = "Allow", Action = ["dynamodb:DescribeTable"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"] },
      { Sid = "DocumentHubQueryProjection", Effect = "Allow", Action = ["dynamodb:Query"], Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"], Condition = { "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }, Null = { "dynamodb:Attributes" = "false" }, StringEquals = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }, "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] } } },
      { Sid = "DevAiGrantStatusTableName", Effect = "Allow", Action = ["ssm:GetParameter"], Resource = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table"] },
      { Sid = "OwnLogGroupOnly", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-withdrawal-check:*"] },
    ]
    error_message = "Function ceiling must be exactly the read and log statements of the role, nothing more."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.withdrawal_check[0].policy).Statement : s if s.Sid != "OwnLogGroupOnly" && (strcontains(jsonencode(s.Action), "*") || strcontains(jsonencode(s.Resource), "*"))]) == 0 && !strcontains(aws_iam_policy.withdrawal_check[0].policy, "\"Action\":\"*\"")
    error_message = "No wildcard in any Action or Resource except the own log group stream suffix. The LeadingKeys prefix stays in a Condition."
  }
  assert {
    condition     = output.withdrawal_check_scheduler_boundary_arn == null && strcontains(file("withdrawal-check-boundary.tf"), "prevent_destroy = true")
    error_message = "Output must be the exact function boundary ARN, nothing for the scheduler yet, and prevent_destroy must stay."
  }
}

run "scheduler_boundary_exact" {
  command = plan

  variables {
    withdrawal_check_scheduler_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.withdrawal_check_scheduler[0].name == "dev-platform-withdrawal-check-scheduler" && aws_iam_policy.withdrawal_check_scheduler[0].path == "/dev-boundary/"
    error_message = "Scheduler boundary name and path."
  }
  assert {
    condition     = jsondecode(aws_iam_policy.withdrawal_check_scheduler[0].policy).Statement == [{ Sid = "InvokeThisFunctionOnly", Effect = "Allow", Action = ["lambda:InvokeFunction"], Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-withdrawal-check"] }]
    error_message = "The scheduler ceiling must allow invoke of this one function."
  }
}

# ---- Review (RPL-633, MAJOR): every attribute-limited statement of the ceiling refuses a request without a projection.
run "ceiling_every_attribute_condition_has_null_guard" {
  command = plan

  variables {
    withdrawal_check_boundary_enabled = true
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.withdrawal_check[0].policy).Statement : s if strcontains(jsonencode(s), "dynamodb:Attributes")]) == 2 && length([for s in jsondecode(aws_iam_policy.withdrawal_check[0].policy).Statement : s if strcontains(jsonencode(s), "dynamodb:Attributes") && try(s.Condition.Null["dynamodb:Attributes"], "") != "false"]) == 0
    error_message = "Each dynamodb:Attributes statement of the ceiling needs Null dynamodb:Attributes = false."
  }
}
