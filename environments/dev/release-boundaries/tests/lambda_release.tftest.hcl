# Mocked contract tests for the DEV Lambda release boundaries (RPL-647). No AWS call. Default off.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:sts::123456789012:assumed-role/test/test", id = "123456789012", user_id = "test" }
  }
}

variables {
  aws_account_id = "123456789012"
  aws_region     = "ap-northeast-2"
  cluster_name   = "dev-shared"
  # Test fixture only.
  db_cluster_identifier = "dev-shared-aurora"
}

run "lambda_release_default_off" {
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
}

run "lambda_release_identity_boundary" {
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

  variables {
    lambda_release_boundaries_enabled = ["identity"]
    release_route_targets = {
      identity = { api_id = "idapi0001", integration_ids = ["intid01"] }
    }
  }

  assert {
    condition     = length(aws_iam_policy.lambda_release) == 1 && aws_iam_policy.lambda_release["identity"].name == "dev-lambda-release-identity"
    error_message = "Exactly one boundary, named dev-lambda-release-identity, must be created."
  }

  assert {
    condition     = aws_iam_policy.lambda_release["identity"].path == "/dev-boundary/"
    error_message = "The boundary must sit under /dev-boundary/."
  }

  assert {
    condition = (
      strcontains(aws_iam_policy.lambda_release["identity"].policy, "lambda:UpdateFunctionCode") &&
      strcontains(aws_iam_policy.lambda_release["identity"].policy, "lambda:PublishVersion") &&
      strcontains(aws_iam_policy.lambda_release["identity"].policy, "function:ranikun-platform-dev-identity:live") &&
      strcontains(aws_iam_policy.lambda_release["identity"].policy, "dev-lambda/identity/*") &&
      strcontains(aws_iam_policy.lambda_release["identity"].policy, "/apis/idapi0001/integrations/intid01")
    )
    error_message = "The identity boundary must carry the same scope as the identity release role (function, live alias, prefix, exact integration)."
  }

  assert {
    condition     = length(regexall("Delete", aws_iam_policy.lambda_release["identity"].policy)) == 0 && length(regexall("\"\\*\"", aws_iam_policy.lambda_release["identity"].policy)) == 0
    error_message = "The boundary may not contain a delete action or a bare wildcard resource."
  }
}

run "lambda_release_rejects_wildcard_ssm" {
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

  variables {
    lambda_release_boundaries_enabled = ["document-hub"]
    release_ssm_parameter_arns = {
      document-hub = "arn:aws:ssm:ap-northeast-2:123456789012:parameter/*"
    }
  }

  expect_failures = [var.release_ssm_parameter_arns]
}
