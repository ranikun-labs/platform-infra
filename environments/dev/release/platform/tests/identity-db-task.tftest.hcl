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

# Default (off): zero resources, null output.
run "off_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.identity_db_task) == 0
    error_message = "With identity_db_task.action = \"\" the task must create zero resources."
  }
  assert {
    condition     = output.identity_db_task_run == null
    error_message = "The run output must be null while off."
  }
}

# Check: one awsvpc definition, existing role only, read-only user, check password only.
run "check_plans_one_definition" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "check"
      expected_version              = 3
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "/dev/platform/identity-db/check-password"
      migrate_db_user               = "identity_owner"
      runtime_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.identity_db_task) == 1 && aws_ecs_task_definition.identity_db_task[0].network_mode == "awsvpc" && aws_ecs_task_definition.identity_db_task[0].family == "dev-identity-db-task"
    error_message = "Check must plan exactly one awsvpc task definition in the dedicated family."
  }
  assert {
    condition     = aws_ecs_task_definition.identity_db_task[0].task_role_arn == null && aws_ecs_task_definition.identity_db_task[0].execution_role_arn == "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
    error_message = "No new role: the task must use only the existing execution role and no task role."
  }
  assert {
    condition     = can(regex("postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must run on the digest-pinned psql image."
  }
  assert {
    condition     = can(regex("\"IDENTITY_DB_ACTION\",\"value\":\"check\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"PGUSER\",\"value\":\"identity_readonly\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must use the read-only user as a plain PGUSER and the check action."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:ssm:us-east-1:123456789012:parameter/dev/platform/identity-db/check-password\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && !can(regex("migrate-password", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must reference only the check password parameter."
  }
  assert {
    condition     = output.identity_db_task_run != null
    error_message = "The run output must be set while on."
  }
}

# Migrate: digest-pinned image, pinned commit, six sha256 entries, migrate password only.
run "migrate_plans_pinned_inputs" {
  command = plan
  variables {
    identity_db_task = {
      action                          = "migrate"
      expected_version                = 3
      db_host                         = "identity-db.internal.example"
      db_name                         = "platform"
      check_db_user                   = "identity_readonly"
      check_password_parameter_name   = "/dev/platform/identity-db/check-password"
      migrate_db_user                 = "identity_owner"
      runtime_db_user                 = "identity_owner"
      migrate_password_parameter_name = "/dev/platform/identity-db/migrate-password"
      migrate_image                   = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha            = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql"                = "1111111111111111111111111111111111111111111111111111111111111111"
        "V2__refresh_session_single_account.sql" = "2222222222222222222222222222222222222222222222222222222222222222"
        "V3__carelog_registration_operation.sql" = "3333333333333333333333333333333333333333333333333333333333333333"
        "V4__account_status_lifecycle.sql"       = "4444444444444444444444444444444444444444444444444444444444444444"
        "V5__dev_ai_access_eligibility.sql"      = "5555555555555555555555555555555555555555555555555555555555555555"
        "V6__shared_signup.sql"                  = "6666666666666666666666666666666666666666666666666666666666666666"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = can(regex("\"image\":\"flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must use the digest-pinned migrate image."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:ssm:us-east-1:123456789012:parameter/dev/platform/identity-db/migrate-password\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && !can(regex("check-password", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must reference only the migrate password parameter."
  }
  assert {
    condition     = can(regex("V6__shared_signup.sql:6666", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"IDENTITY_MIGRATION_SHA\",\"value\":\"0123456789abcdef0123456789abcdef01234567\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must carry the pinned commit and the six sha256 entries."
  }
  # Secret hygiene: no password-like name in the plain environment; exactly one secret is referenced by ARN.
  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].environment : e.name if can(regex("PASSWORD|SECRET|TOKEN", e.name))]) == 0
    error_message = "No password-like name may appear in the plain environment."
  }
  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].secrets) == 1 && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].secrets[0].name == "IDENTITY_DB_PASSWORD"
    error_message = "Exactly one secret, IDENTITY_DB_PASSWORD, must be referenced."
  }
}

run "reject_bad_action" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "apply"
      expected_version              = 3
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "/dev/platform/identity-db/check-password"
      migrate_db_user               = "identity_owner"
      runtime_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_migrate_tag_not_digest" {
  command = plan
  variables {
    identity_db_task = {
      action                          = "migrate"
      expected_version                = 3
      db_host                         = "identity-db.internal.example"
      db_name                         = "platform"
      check_db_user                   = "identity_readonly"
      check_password_parameter_name   = "/dev/platform/identity-db/check-password"
      migrate_db_user                 = "identity_owner"
      runtime_db_user                 = "identity_owner"
      migrate_password_parameter_name = "/dev/platform/identity-db/migrate-password"
      migrate_image                   = "flyway/flyway:10"
      migration_commit_sha            = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql"                = "1111111111111111111111111111111111111111111111111111111111111111"
        "V2__refresh_session_single_account.sql" = "2222222222222222222222222222222222222222222222222222222222222222"
        "V3__carelog_registration_operation.sql" = "3333333333333333333333333333333333333333333333333333333333333333"
        "V4__account_status_lifecycle.sql"       = "4444444444444444444444444444444444444444444444444444444444444444"
        "V5__dev_ai_access_eligibility.sql"      = "5555555555555555555555555555555555555555555555555555555555555555"
        "V6__shared_signup.sql"                  = "6666666666666666666666666666666666666666666666666666666666666666"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_migrate_image_empty" {
  command = plan
  variables {
    identity_db_task = {
      action                          = "migrate"
      expected_version                = 3
      db_host                         = "identity-db.internal.example"
      db_name                         = "platform"
      check_db_user                   = "identity_readonly"
      check_password_parameter_name   = "/dev/platform/identity-db/check-password"
      migrate_db_user                 = "identity_owner"
      runtime_db_user                 = "identity_owner"
      migrate_password_parameter_name = "/dev/platform/identity-db/migrate-password"
      migration_commit_sha            = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql"                = "1111111111111111111111111111111111111111111111111111111111111111"
        "V2__refresh_session_single_account.sql" = "2222222222222222222222222222222222222222222222222222222222222222"
        "V3__carelog_registration_operation.sql" = "3333333333333333333333333333333333333333333333333333333333333333"
        "V4__account_status_lifecycle.sql"       = "4444444444444444444444444444444444444444444444444444444444444444"
        "V5__dev_ai_access_eligibility.sql"      = "5555555555555555555555555555555555555555555555555555555555555555"
        "V6__shared_signup.sql"                  = "6666666666666666666666666666666666666666666666666666666666666666"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_missing_expected_version" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "check"
      expected_version              = 0
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "/dev/platform/identity-db/check-password"
      migrate_db_user               = "identity_owner"
      runtime_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_migrate_at_six" {
  command = plan
  variables {
    identity_db_task = {
      action                          = "migrate"
      expected_version                = 6
      db_host                         = "identity-db.internal.example"
      db_name                         = "platform"
      check_db_user                   = "identity_readonly"
      check_password_parameter_name   = "/dev/platform/identity-db/check-password"
      migrate_db_user                 = "identity_owner"
      runtime_db_user                 = "identity_owner"
      migrate_password_parameter_name = "/dev/platform/identity-db/migrate-password"
      migrate_image                   = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha            = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql"                = "1111111111111111111111111111111111111111111111111111111111111111"
        "V2__refresh_session_single_account.sql" = "2222222222222222222222222222222222222222222222222222222222222222"
        "V3__carelog_registration_operation.sql" = "3333333333333333333333333333333333333333333333333333333333333333"
        "V4__account_status_lifecycle.sql"       = "4444444444444444444444444444444444444444444444444444444444444444"
        "V5__dev_ai_access_eligibility.sql"      = "5555555555555555555555555555555555555555555555555555555555555555"
        "V6__shared_signup.sql"                  = "6666666666666666666666666666666666666666666666666666666666666666"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_incomplete_sha_map" {
  command = plan
  variables {
    identity_db_task = {
      action                          = "migrate"
      expected_version                = 3
      db_host                         = "identity-db.internal.example"
      db_name                         = "platform"
      check_db_user                   = "identity_readonly"
      check_password_parameter_name   = "/dev/platform/identity-db/check-password"
      migrate_db_user                 = "identity_owner"
      runtime_db_user                 = "identity_owner"
      migrate_password_parameter_name = "/dev/platform/identity-db/migrate-password"
      migrate_image                   = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha            = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql" = "1111111111111111111111111111111111111111111111111111111111111111"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_password_arn_not_name" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "check"
      expected_version              = 3
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "arn:aws:ssm:us-east-1:123456789012:parameter/dev/x"
      migrate_db_user               = "identity_owner"
      runtime_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_role_from_other_account" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "check"
      expected_version              = 3
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "/dev/platform/identity-db/check-password"
      migrate_db_user               = "identity_owner"
      runtime_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::999999999999:role/other"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_runtime_account_missing" {
  command = plan
  variables {
    identity_db_task = {
      action                        = "check"
      expected_version              = 3
      db_host                       = "identity-db.internal.example"
      db_name                       = "platform"
      check_db_user                 = "identity_readonly"
      check_password_parameter_name = "/dev/platform/identity-db/check-password"
      migrate_db_user               = "identity_owner"
      execution_role_arn            = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name                = "/ecs/existing-identity-db"
      security_group_id             = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_inputs_missing_when_on" {
  command = plan
  variables {
    identity_db_task = { action = "check", expected_version = 3 }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}
