# RPL-633 withdrawn-document erase ceilings. Mock provider, plan only. No AWS call.
# The mock and the eight import overrides are the same setup as withdrawal_check_boundary.tftest.hcl.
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


run "erase_boundaries_default_off" {
  command = plan

  assert {
    condition     = output.withdrawal_erase_boundary_arn == null && output.withdrawal_erase_scheduler_boundary_arn == null
    error_message = "Both erase ceilings must be absent while their switches are off."
  }
}

run "erase_function_ceiling_exact" {
  command = plan
  variables {
    withdrawal_erase_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.withdrawal_erase[0].name == "dev-platform-withdrawal-hub-erase"
    error_message = "Function ceiling must be named dev-platform-withdrawal-hub-erase."
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.withdrawal_erase[0].policy).Statement) == 9
    error_message = "Function ceiling must hold the nine statements (eight role statements: five read, three write; plus the own-log statement)."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.withdrawal_erase[0].policy, "PutItem") && !strcontains(aws_iam_policy.withdrawal_erase[0].policy, "TransactWriteItems")
    error_message = "Function ceiling must have no insert or transaction verb."
  }

  assert {
    condition     = aws_iam_policy.withdrawal_erase[0].path == "/dev-boundary/"
    error_message = "The ceiling must live under /dev-boundary/."
  }
}

run "erase_scheduler_ceiling_exact" {
  command = plan
  variables {
    withdrawal_erase_scheduler_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.withdrawal_erase_scheduler[0].name == "dev-platform-withdrawal-hub-erase-scheduler"
    error_message = "Scheduler ceiling must be named dev-platform-withdrawal-hub-erase-scheduler."
  }

  assert {
    condition     = jsondecode(aws_iam_policy.withdrawal_erase_scheduler[0].policy).Statement == [{ Sid = "InvokeThisFunctionOnly", Effect = "Allow", Action = ["lambda:InvokeFunction"], Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-withdrawal-hub-erase"] }]
    error_message = "Scheduler ceiling must be the one invoke statement."
  }
}
