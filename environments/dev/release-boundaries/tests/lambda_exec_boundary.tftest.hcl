# Mocked contract tests for the product Lambda execution-role ceiling (RPL-647). No AWS call. Default off.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:sts::123456789012:assumed-role/test/test", id = "123456789012", user_id = "test" }
  }
}

variables {
  aws_account_id        = "123456789012"
  aws_region            = "ap-northeast-2"
  cluster_name          = "dev-shared"
  db_cluster_identifier = "dev-shared-aurora"
}

run "exec_ceiling_default_creates_nothing" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }
  assert {
    condition     = length(aws_iam_policy.lambda_exec) == 0
    error_message = "With the default empty input no execution ceiling may be planned."
  }
}

run "one_product_stays_inside_its_own_prefix" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }

  variables {
    lambda_exec_boundaries = {
      sample-svc = {
        function_name       = "ranikun-sample-dev-lambda"
        dynamodb_table_arns = ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/sample-table"]
      }
    }
  }

  assert {
    condition     = aws_iam_policy.lambda_exec["sample-svc"].path == "/dev-boundary/" && aws_iam_policy.lambda_exec["sample-svc"].name == "ranikun-sample-svc-dev-execution"
    error_message = "The ceiling must sit at /dev-boundary/ranikun-<product>-dev-execution."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.lambda_exec["sample-svc"].policy, "ranikun/dev/other")
    error_message = "A ceiling for one product must not name another product's secret or SSM path."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.lambda_exec["sample-svc"].policy, "iam:")
    error_message = "The execution ceiling must not allow any IAM action."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.lambda_exec["sample-svc"].policy).Statement : s if contains(s.Resource, "*")]) == 0
    error_message = "Without vpc_enabled no statement may use the bare * resource."
  }
}

run "module_actions_are_inside_the_ceiling" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }

  variables {
    lambda_exec_boundaries = {
      sample-svc = {
        function_name       = "ranikun-sample-dev-lambda"
        dynamodb_table_arns = ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/sample-table"]
      }
    }
  }

  # Actions the product-lambda module uses (modules/product-lambda/main.tf). A missing action would block the module's role.
  assert {
    condition = alltrue([for a in [
      "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue", "ssm:GetParameters",
      "kms:Decrypt", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query",
    ] : contains(flatten([for s in jsondecode(aws_iam_policy.lambda_exec["sample-svc"].policy).Statement : s.Action]), a)])
    error_message = "The ceiling is missing an action the product-lambda module uses."
  }
  assert {
    condition     = contains(jsondecode(aws_iam_policy.lambda_exec["sample-svc"].policy).Statement[0].Resource, "arn:aws:logs:ap-northeast-2:123456789012:log-group:/aws/lambda/ranikun-sample-dev-lambda:*")
    error_message = "The log resource must be the function's own log group (module: /aws/lambda/<name>:*)."
  }
}

run "vpc_option_adds_only_the_eni_statement" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }

  variables {
    lambda_exec_boundaries = {
      sample-svc = {
        function_name = "ranikun-sample-dev-lambda"
        vpc_enabled   = true
      }
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.lambda_exec["sample-svc"].policy).Statement : s if s.Sid == "VpcEniForLambdaOnly"]) == 1
    error_message = "vpc_enabled must add exactly one VPC ENI statement."
  }
}

run "reject_wildcard_dynamodb_table" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }

  variables {
    lambda_exec_boundaries = {
      sample-svc = {
        function_name       = "ranikun-sample-dev-lambda"
        dynamodb_table_arns = ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/*"]
      }
    }
  }

  expect_failures = [var.lambda_exec_boundaries]
}

run "reject_uppercase_product_key" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 0
    error_message = "With the switch empty, no release boundary may be created."
  }

  variables {
    lambda_exec_boundaries = {
      Sample-Svc = {
        function_name = "ranikun-sample-dev-lambda"
      }
    }
  }

  expect_failures = [var.lambda_exec_boundaries]
}
