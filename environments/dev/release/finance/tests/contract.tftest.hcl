mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}
variables {
  permissions_boundaries = {
    finance = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy" }
  }
  # Test-only expected pattern; these are not observed minted application claims.
  github_oidc_subjects = {
    finance = { publish = "repo:ranikun-labs@211108135/finance-harness-be@1331151117:environment:dev-finance-publish", deploy = "repo:ranikun-labs@211108135/finance-harness-be@1331151117:environment:dev-finance-deploy" }
  }
  aws_account_id           = "123456789012"
  aws_region               = "us-east-1"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  cluster_name             = "dev-shared"
}
run "release_contract" {
  command = plan
  assert {
    condition     = module.release["finance"].ecs_service_name == "ranikun-finance-dev-api"
    error_message = "The workload must use the service's existing name."
  }
}
run "reject_wrong_provider" {
  command = plan
  variables { github_oidc_provider_arn = "arn:aws:iam::999999999999:oidc-provider/token.actions.githubusercontent.com" }
  expect_failures = [var.github_oidc_provider_arn]
}

run "ecr_name" {
  command = plan
  assert {
    condition     = module.release["finance"].ecr_repository_name == "ranikun/finance/api"
    error_message = "ECR repository name mismatch."
  }
}

# RPL-636: finance applied-SHA parameter. Off by default creates nothing; on creates one parameter and one GetParameter grant.
run "finance_applied_sha_default_off" {
  command = plan

  assert {
    condition     = length(aws_ssm_parameter.db_applied_sha) == 0 && length(aws_iam_role_policy.deployer_db_applied_sha) == 0
    error_message = "With db_applied_sha_ssm_enabled = false, the finance applied-SHA parameter and grant must not exist."
  }
}

run "finance_applied_sha_enabled_contract" {
  command = plan

  variables {
    db_applied_sha_ssm_enabled = true
  }

  assert {
    condition     = aws_ssm_parameter.db_applied_sha[0].name == "/ranikun/dev/finance/db-applied-sha"
    error_message = "The finance applied-SHA parameter name must be exactly /ranikun/dev/finance/db-applied-sha."
  }
  assert {
    condition     = aws_ssm_parameter.db_applied_sha[0].type == "String" && aws_ssm_parameter.db_applied_sha[0].value == "PLACEHOLDER-SEED-REQUIRED"
    error_message = "The parameter must be a String with the non-SHA placeholder. The value is literal in code, not a variable."
  }
  assert {
    condition     = aws_iam_role_policy.deployer_db_applied_sha[0].role == module.release["finance"].deployer_role_name
    error_message = "The grant must attach to the finance deployer role only."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha[0].statement : s.actions])) == toset(["ssm:GetParameter"])
    error_message = "The finance grant must allow exactly ssm:GetParameter (no PutParameter)."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha[0].statement : s.resources])) == toset(["arn:aws:ssm:us-east-1:123456789012:parameter/ranikun/dev/finance/db-applied-sha"])
    error_message = "The finance grant must name exactly its own parameter ARN (no wildcard, no other service)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deployer_db_applied_sha[0].statement) == 1
    error_message = "The finance grant must be a single statement."
  }
}
