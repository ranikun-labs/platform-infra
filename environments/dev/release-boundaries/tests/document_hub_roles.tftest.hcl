# RPL-633 role ceilings for the document hub (MCP role, erasure role). Mock provider, plan only. No AWS call.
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
    condition     = length(aws_iam_policy.document_hub_mcp_resource) == 0 && length(aws_iam_policy.document_hub_erasure) == 0
    error_message = "Both switches off must create no policy."
  }
  assert {
    condition     = output.mcp_resource_boundary_arn == null && output.document_hub_erasure_boundary_arn == null
    error_message = "Both outputs must be null while the switches are off."
  }
}

run "mcp_keeps_every_shared_statement_and_adds_one" {
  command = plan

  variables {
    document_hub_mcp_boundary_enabled = true
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.document_hub_mcp_resource[0].policy).Statement) == 5
    error_message = "The MCP ceiling must be the four shared statements plus exactly one statement."
  }
  assert {
    condition = jsondecode(aws_iam_policy.document_hub_mcp_resource[0].policy).Statement[length(jsondecode(aws_iam_policy.document_hub_mcp_resource[0].policy).Statement) - 1] == jsondecode(jsonencode({
      Sid      = "DocumentHubMcpAliasInvoke"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:mcp"]
    }))
    error_message = "The added statement must allow only the mcp alias."
  }
}

run "erasure_no_return_values_and_single_table" {
  command = plan

  variables {
    document_hub_erasure_boundary_enabled = true
  }

  assert {
    condition     = length(aws_iam_policy.document_hub_erasure) == 1
    error_message = "The erasure ceiling must be created when its switch is on."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.document_hub_erasure[0].policy, "\"Resource\":\"*\"") && !strcontains(aws_iam_policy.document_hub_erasure[0].policy, "\"Action\":\"*\"")
    error_message = "No wildcard Action or Resource in the erasure ceiling."
  }
  assert {
    condition     = strcontains(aws_iam_policy.document_hub_erasure[0].policy, "StringEqualsIfExists") && strcontains(aws_iam_policy.document_hub_erasure[0].policy, "dynamodb:ReturnValues")
    error_message = "UpdateItem and DeleteItem must be limited by dynamodb:ReturnValues NONE (IfExists)."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.document_hub_erasure[0].policy).Statement : s if contains(s.Action, "dynamodb:ReturnValues")]) == 0
    error_message = "ReturnValues must be a condition, never an action."
  }
}
