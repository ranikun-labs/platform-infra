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

# Check: one awsvpc definition, existing role only, secret references by ARN and JSON key, no plain user name.
run "check_plans_one_definition" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.identity_db_task) == 1 && aws_ecs_task_definition.identity_db_task[0].network_mode == "awsvpc" && aws_ecs_task_definition.identity_db_task[0].family == "dev-identity-db-task"
    error_message = "Check must plan exactly one awsvpc task definition in the dedicated family."
  }
  assert {
    condition     = aws_ecs_task_definition.identity_db_task[0].task_role_arn == null && aws_ecs_task_definition.identity_db_task[0].execution_role_arn == "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
    error_message = "No new role: only the existing execution role and no task role."
  }
  assert {
    condition     = can(regex("postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must run on the digest-pinned psql image."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf:username::\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf:password::\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must reference the check secret's username and password keys."
  }
  assert {
    condition     = !can(regex("migrate-GhIjKl", aws_ecs_task_definition.identity_db_task[0].container_definitions)) || can(regex("IDENTITY_EXPECTED_OWNER", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "The migrate secret may appear only as the owner-name reference."
  }
  assert {
    condition     = output.identity_db_task_run != null
    error_message = "The run output must be set while on."
  }
}

# Migrate: digest-pinned image, pinned commit, six sha256 entries, migrate secret for the login.
run "migrate_plans_pinned_inputs" {
  command = plan
  variables {
    identity_db_task = {
      action               = "migrate"
      expected_version     = 3
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      runtime_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/runtime-MnOpQr"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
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
    condition     = can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl:password::\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && !can(regex("check-AbCdEf", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must reference only the migrate secret for the login (no check secret)."
  }
  assert {
    condition     = can(regex("V6__shared_signup.sql:6666", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"IDENTITY_MIGRATION_SHA\",\"value\":\"0123456789abcdef0123456789abcdef01234567\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must carry the pinned commit and the six sha256 entries."
  }
  # Secret hygiene: no credential or user name in the plain environment; secrets are referenced only as valueFrom.
  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].environment : e.name if can(regex("PASSWORD|SECRET|TOKEN|USER", e.name))]) == 0
    error_message = "No password-like or user name may appear in the plain environment."
  }
  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].secrets) == 4
    error_message = "Exactly four secret references: login user, login password, owner name, runtime name."
  }
}

run "reject_bad_action" {
  command = plan
  variables {
    identity_db_task = {
      action             = "apply"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_ssm_name_instead_of_secret" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "/dev/platform/identity-db/check-password"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_secret_without_suffix" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_secret_from_other_account" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:999999999999:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_migrate_tag_not_digest" {
  command = plan
  variables {
    identity_db_task = {
      action               = "migrate"
      expected_version     = 3
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      migrate_image        = "flyway/flyway:10"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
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
      action               = "migrate"
      expected_version     = 3
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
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
      action             = "check"
      expected_version   = 0
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_migrate_at_six" {
  command = plan
  variables {
    identity_db_task = {
      action               = "migrate"
      expected_version     = 6
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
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
      action               = "migrate"
      expected_version     = 3
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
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

run "reject_inputs_missing_when_on" {
  command = plan
  variables {
    identity_db_task = { action = "check", expected_version = 3 }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}
