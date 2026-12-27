# RPL-565 identity transfer rehearsal boundary. Mock provider, plan only. No AWS call.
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

run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_policy.identity_transfer_staging) == 0 && output.identity_transfer_staging_boundary_arn == null
    error_message = "The default must create no identity transfer boundary."
  }
}

run "ceiling_is_rehearsal_tables_only" {
  command = plan

  variables {
    identity_transfer_staging_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.identity_transfer_staging[0].name == "dev-identity-stg-transfer" && aws_iam_policy.identity_transfer_staging[0].path == "/dev-boundary/"
    error_message = "The boundary must sit under /dev-boundary/ with the name the staging roles reference."
  }
  assert {
    condition = sort(distinct(flatten([for s in jsondecode(aws_iam_policy.identity_transfer_staging[0].policy).Statement : s.Action if s.Effect == "Allow"]))) == sort([
      "dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:DescribeTable", "dynamodb:GetItem",
      "dynamodb:PutItem", "dynamodb:Query", "dynamodb:Scan", "dynamodb:UpdateItem",
    ])
    error_message = "The ceiling must allow only the item and describe actions the two roles need."
  }
  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.identity_transfer_staging[0].policy).Statement : s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-*"] if s.Effect == "Allow"])
    error_message = "Allowed resources must be the dev-identity-stg-* rehearsal tables only."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.identity_transfer_staging[0].policy).Statement : s if s.Effect == "Deny" && s.Action == ["dynamodb:*"] && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-*"]]) == 1
    error_message = "Operating tables (dev-platform-*) must be denied for every DynamoDB action."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.identity_transfer_staging[0].policy).Statement : s if s.Effect == "Deny" && contains(s.Action, "iam:*")]) == 1
    error_message = "The ceiling must deny IAM and role assumption."
  }
}
