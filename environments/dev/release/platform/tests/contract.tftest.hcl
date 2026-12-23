mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}
variables {
  permissions_boundaries = {
    gateway = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy" }
    core    = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy" }
  }
  # Test-only expected pattern; these are not observed minted application claims.
  github_oidc_subjects = {
    gateway = { publish = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-gateway-publish", deploy = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-gateway-deploy" }
    core    = { publish = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-core-publish", deploy = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-core-deploy" }
  }
  aws_account_id           = "123456789012"
  aws_region               = "us-east-1"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  cluster_name             = "dev-shared"
  name_prefix              = "ranikun-platform-dev"
}
run "release_contract" {
  command = plan
  assert {
    condition     = module.release["gateway"].ecs_service_name == "ranikun-platform-dev-gateway"
    error_message = "The workload must use the service's existing name."
  }
}
run "reject_wrong_provider" {
  command = plan
  variables { github_oidc_provider_arn = "arn:aws:iam::999999999999:oidc-provider/token.actions.githubusercontent.com" }
  expect_failures = [var.github_oidc_provider_arn]
}

run "ecr_name_gateway" {
  command = plan
  assert {
    condition     = module.release["gateway"].ecr_repository_name == "ranikun/platform/gateway"
    error_message = "The ECR repository name must match the workload contract."
  }
}

run "ecr_name_core" {
  command = plan
  assert {
    condition     = module.release["core"].ecr_repository_name == "ranikun/platform/core"
    error_message = "The ECR repository name must match the workload contract."
  }
}

# RPL-636: core applied-SHA parameter. Off by default creates nothing; on creates one parameter and one GetParameter grant.
run "core_applied_sha_default_off" {
  command = plan

  assert {
    condition     = length(aws_ssm_parameter.db_applied_sha) == 0 && length(aws_iam_role_policy.deployer_db_applied_sha) == 0
    error_message = "With db_applied_sha_ssm_enabled = false, the core applied-SHA parameter and grant must not exist."
  }
}

run "core_applied_sha_enabled_contract" {
  command = plan

  variables {
    db_applied_sha_ssm_enabled = true
  }

  assert {
    condition     = aws_ssm_parameter.db_applied_sha[0].name == "/ranikun/dev/core/db-applied-sha"
    error_message = "The core applied-SHA parameter name must be exactly /ranikun/dev/core/db-applied-sha."
  }
  assert {
    condition     = aws_ssm_parameter.db_applied_sha[0].type == "String" && aws_ssm_parameter.db_applied_sha[0].value == "PLACEHOLDER-SEED-REQUIRED"
    error_message = "The parameter must be a String with the non-SHA placeholder. The value is literal in code, not a variable."
  }
  assert {
    condition     = aws_iam_role_policy.deployer_db_applied_sha[0].role == module.release["core"].deployer_role_name
    error_message = "The grant must attach to the core deployer role only."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha[0].statement : s.actions])) == toset(["ssm:GetParameter"])
    error_message = "The core grant must allow exactly ssm:GetParameter (no PutParameter)."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha[0].statement : s.resources])) == toset(["arn:aws:ssm:us-east-1:123456789012:parameter/ranikun/dev/core/db-applied-sha"])
    error_message = "The core grant must name exactly its own parameter ARN (no wildcard, no other service)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deployer_db_applied_sha[0].statement) == 1
    error_message = "The core grant must be a single statement."
  }
}
