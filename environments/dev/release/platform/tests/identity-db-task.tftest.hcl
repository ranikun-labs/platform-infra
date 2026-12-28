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

# Check: one container on the digest-pinned psql image, read-only session settings, secret keys only, CA sha required.
run "check_plans_one_container" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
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
    condition     = length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)) == 1 && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].name == "identity-db-check"
    error_message = "Check must be exactly one container."
  }
  assert {
    condition     = can(regex("\"image\":\"postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must run on the digest-pinned psql image."
  }
  assert {
    condition     = can(regex("\"PGOPTIONS\",\"value\":\"-c search_path=pg_catalog -c lock_timeout=3s -c default_transaction_read_only=on\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must set PGOPTIONS with default_transaction_read_only=on."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf:username::\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf:password::\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Check must reference the check secret's username and password keys."
  }
  assert {
    condition     = output.identity_db_task_run != null
    error_message = "The run output must be set while on."
  }
}

# Migrate: three chained containers, digest-pinned psql and Flyway images, pinned commit, six sha256 entries.
run "migrate_plans_three_containers" {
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
      psql_image           = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      rds_ca_sha256        = "7777777777777777777777777777777777777777777777777777777777777777"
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
    condition     = length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)) == 3
    error_message = "Migrate must be exactly three containers: pre, flyway, post."
  }
  assert {
    condition     = [for c in jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions) : c.name] == ["identity-db-pre", "identity-db-flyway", "identity-db-post"]
    error_message = "Migrate container order must be pre, flyway, post."
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[1].dependsOn[0].containerName == "identity-db-pre" && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[1].dependsOn[0].condition == "SUCCESS" && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[2].dependsOn[0].containerName == "identity-db-flyway" && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[2].dependsOn[0].condition == "SUCCESS"
    error_message = "Flyway must depend on pre SUCCESS and post must depend on flyway SUCCESS."
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[2].essential == true && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].essential == false && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[1].essential == false
    error_message = "Only the post container is essential (pre and flyway are not, the chain's last step ends the task)."
  }
  assert {
    condition     = can(regex("\"image\":\"flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("\"REDGATE_DISABLE_TELEMETRY\",\"value\":\"true\"", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Flyway must use the digest-pinned image with telemetry disabled."
  }
  assert {
    condition     = can(regex("socketTimeout=120", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("tcpKeepAlive=true", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("statement_timeout = '60s'", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("idle_in_transaction_session_timeout = '60s'", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Flyway JDBC URL and FLYWAY_INIT_SQL must carry the connection and session timeouts."
  }
  assert {
    condition     = can(regex("\"IDENTITY_MIGRATION_SHA\",\"value\":\"0123456789abcdef0123456789abcdef01234567\"", aws_ecs_task_definition.identity_db_task[0].container_definitions)) && can(regex("V6__shared_signup.sql:6666", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must carry the pinned commit and the six sha256 entries."
  }
  assert {
    condition     = can(regex("\"IDENTITY_RDS_CA_SHA256\",\"value\":\"7777", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "The RDS CA sha256 input must reach the psql containers."
  }
  # Secret hygiene: the plain environment holds no user name or password; psql and flyway get them only as valueFrom.
  assert {
    condition     = length(flatten([for c in jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions) : [for e in c.environment : e.name if can(regex("PASSWORD|SECRET|TOKEN|USER", e.name))]])) == 0
    error_message = "No password-like or user name may appear in any plain environment."
  }
  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].secrets) == 4 && length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[2].secrets) == 4 && length(jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[1].secrets) == 2
    error_message = "pre and post take four secret references each (login user and password, owner name, runtime name); flyway takes two (owner user and password)."
  }
  assert {
    condition     = !can(regex("check-AbCdEf", aws_ecs_task_definition.identity_db_task[0].container_definitions))
    error_message = "Migrate must not reference the read-only check secret at all."
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[1].mountPoints[0].readOnly == true && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[2].mountPoints[0].readOnly == true && jsondecode(aws_ecs_task_definition.identity_db_task[0].container_definitions)[0].mountPoints[0].readOnly == false
    error_message = "The work volume is writable only for pre and read-only for flyway and post."
  }
}

# Bad action is rejected by the variable validation.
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

# A bare SSM parameter name is no longer accepted: only a full Secrets Manager ARN.
run "reject_ssm_name_instead_of_secret" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "/dev/identity/check/password"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

# A secret ARN without the -XXXXXX random suffix is rejected.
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
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

# A secret ARN from another account or region is rejected.
run "reject_other_account_secret" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:999999999999:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

# Tag-only images are rejected for psql and for Flyway (digest required).
run "reject_tag_psql_image" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres:16"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

run "reject_tag_flyway_image" {
  command = plan
  variables {
    identity_db_task = {
      action               = "migrate"
      expected_version     = 3
      db_host              = "identity-db.internal.example"
      db_name              = "platform"
      check_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image           = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      migrate_image        = "flyway/flyway:latest"
      rds_ca_sha256        = "7777777777777777777777777777777777777777777777777777777777777777"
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

# RDS CA sha256 is a required input and must be a lowercase 64-hex value.
run "reject_missing_rds_ca_sha" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

run "reject_bad_rds_ca_sha" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 3
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "ABCDEF"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

# expected_version 0 (not set) passes the variable check; the resource precondition stops the plan.
run "reject_expected_version_zero" {
  command = plan
  variables {
    identity_db_task = {
      action             = "check"
      expected_version   = 0
      db_host            = "identity-db.internal.example"
      db_name            = "platform"
      check_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/check-AbCdEf"
      migrate_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:dev/identity/migrate-GhIjKl"
      psql_image         = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      rds_ca_sha256      = "7777777777777777777777777777777777777777777777777777777777777777"
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}

# migrate at expected_version 6 is rejected (nothing to apply).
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
      psql_image           = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      rds_ca_sha256        = "7777777777777777777777777777777777777777777777777777777777777777"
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

# An incomplete migration sha256 map (five entries) is rejected.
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
      psql_image           = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
      migrate_image        = "flyway/flyway@sha256:0000000000000000000000000000000000000000000000000000000000000001"
      rds_ca_sha256        = "7777777777777777777777777777777777777777777777777777777777777777"
      migration_commit_sha = "0123456789abcdef0123456789abcdef01234567"
      migration_sha256 = {
        "V1__identity_schema.sql"                = "1111111111111111111111111111111111111111111111111111111111111111"
        "V2__refresh_session_single_account.sql" = "2222222222222222222222222222222222222222222222222222222222222222"
        "V3__carelog_registration_operation.sql" = "3333333333333333333333333333333333333333333333333333333333333333"
        "V4__account_status_lifecycle.sql"       = "4444444444444444444444444444444444444444444444444444444444444444"
        "V5__dev_ai_access_eligibility.sql"      = "5555555555555555555555555555555555555555555555555555555555555555"
      }
      execution_role_arn = "arn:aws:iam::123456789012:role/existing-identity-db-task-execution"
      log_group_name     = "/ecs/existing-identity-db"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.identity_db_task]
}

# Turned on without the required inputs: the precondition stops the plan.
run "reject_inputs_missing_when_on" {
  command = plan
  variables {
    identity_db_task = {
      action           = "check"
      expected_version = 3
      check_secret_arn = ""
    }
  }
  expect_failures = [aws_ecs_task_definition.identity_db_task]
}
