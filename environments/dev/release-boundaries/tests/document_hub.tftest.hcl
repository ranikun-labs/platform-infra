# RPL-633 document hub boundary. Mock provider, plan only. No AWS call.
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
    condition     = length(aws_iam_policy.document_hub) == 0 && output.document_hub_boundary_arn == null
    error_message = "The default must create no document hub boundary."
  }
}

run "exact_ceiling" {
  command = plan

  variables {
    document_hub_boundary_enabled = true
  }

  assert {
    condition     = aws_iam_policy.document_hub[0].name == "dev-platform-document-hub" && aws_iam_policy.document_hub[0].path == "/dev-boundary/"
    error_message = "The boundary must sit under /dev-boundary/ with its own name."
  }
  assert {
    condition = jsondecode(aws_iam_policy.document_hub[0].policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "DocumentHubTableItems"
          Effect   = "Allow"
          Action   = ["dynamodb:BatchGetItem", "dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        },
        {
          Sid      = "DocumentHubOwnLogGroupWrite"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-document-hub:*"]
        },
        {
          Sid      = "IdentityAccountCheckInvoke"
          Effect   = "Allow"
          Action   = ["lambda:InvokeFunction"]
          Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-platform-dev-identity:document-hub"]
        },
      ]
    }))
    error_message = "The ceiling must be exactly the hub table items, its own log group and the one Identity alias."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.lambda.policy, "lambda:InvokeFunction") && !strcontains(aws_iam_policy.lambda.policy, "document-hub")
    error_message = "The shared dev-platform-lambda ceiling must not change with this switch."
  }
}
