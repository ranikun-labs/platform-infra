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

# Default (disabled): the check creates no resources.
run "disabled_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 0 && length(aws_iam_role.core_db_check_execution) == 0 && length(aws_cloudwatch_log_group.core_db_check) == 0 && length(aws_iam_role_policy.core_db_check_execution) == 0
    error_message = "With core_db_readonly_check_enabled=false the check must create zero resources."
  }
  assert {
    condition     = output.core_db_readonly_check_task_family == null
    error_message = "The task family output must be null while disabled."
  }
}

# Enabled: exactly four resources, no task role, awsvpc on Fargate, read-only command, secret referenced by ARN only.
run "enabled_plans_four_resources" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      image         = "example/psql@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      db_host       = "core-db.internal.example"
      db_port       = 5432
      db_name       = "platform"
      db_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/core/db-readonly-AbCdEf"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 1 && length(aws_iam_role.core_db_check_execution) == 1 && length(aws_cloudwatch_log_group.core_db_check) == 1 && length(aws_iam_role_policy.core_db_check_execution) == 1
    error_message = "Enabled check must plan exactly one log group, one execution role, one inline policy and one task definition."
  }
  assert {
    condition     = aws_ecs_task_definition.core_db_check[0].network_mode == "awsvpc" && aws_ecs_task_definition.core_db_check[0].family == "dev-core-db-readonly-check"
    error_message = "Task definition must be awsvpc with the dedicated family."
  }
  assert {
    condition     = aws_ecs_task_definition.core_db_check[0].task_role_arn == null
    error_message = "The check must have no task role (psql calls no AWS API)."
  }
  assert {
    condition     = can(regex("default_transaction_read_only = on", aws_ecs_task_definition.core_db_check[0].container_definitions)) && !can(regex("(?i)(insert|update|delete|drop|alter|create) ", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "The command must run in a read-only transaction and contain no write statements."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/core/db-readonly-AbCdEf:username::\"", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "DB user must come from the read-only secret, not from plain environment."
  }
}

run "enabled_without_image_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      db_host       = "core-db.internal.example"
      db_name       = "platform"
      db_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/core/db-readonly-AbCdEf"
    }
  }
  expect_failures = [aws_ecs_task_definition.core_db_check]
}

run "reject_tag_image" {
  command = plan
  variables {
    core_db_readonly_check = { image = "example/psql:16" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_credentials_in_host" {
  command = plan
  variables {
    core_db_readonly_check = { db_host = "user:pass@core-db.internal.example" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_secret_from_other_account" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      image         = "example/psql@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      db_host       = "core-db.internal.example"
      db_name       = "platform"
      db_secret_arn = "arn:aws:secretsmanager:us-east-1:999999999999:secret:ranikun/dev/core/db-readonly-AbCdEf"
    }
  }
  expect_failures = [aws_ecs_task_definition.core_db_check]
}
