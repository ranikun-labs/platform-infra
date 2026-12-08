# Mocked contract tests: no AWS calls. Plan-only, so no state is read or written.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  aws_account_id = "124495093425"
  aws_region     = "ap-northeast-2"
  cluster_name   = "dev-shared"
}

run "eight_boundaries_at_live_paths" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::124495093425:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  assert {
    condition     = length(local.services) == 4
    error_message = "Exactly four release services (carelog, finance, core, gateway) must have publish and deploy boundaries."
  }
  assert {
    condition     = aws_iam_policy.deploy["carelog"].path == "/dev-boundary/" && aws_iam_policy.publish["carelog"].path == "/dev-boundary/"
    error_message = "Boundaries must use the live path /dev-boundary/."
  }
  assert {
    condition     = aws_iam_policy.deploy["carelog"].name == "ranikun-carelog-dev-api-github-deploy"
    error_message = "Boundary name must be <service>-github-<phase>."
  }
}

run "reject_wrong_account_format" {
  command = plan
  variables {
    aws_account_id = "1244950934"
  }
  expect_failures = [var.aws_account_id]
}

run "reject_non_dev_cluster" {
  command = plan
  variables {
    cluster_name = "prod-shared"
  }
  expect_failures = [var.cluster_name]
}
