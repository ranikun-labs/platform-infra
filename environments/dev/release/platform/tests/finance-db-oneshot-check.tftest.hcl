mock_provider "aws" {
  # Other modules in this root use policy documents; this mock only covers them. The Finance check has none.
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

run "oneshot_disabled_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.finance_db_oneshot) == 0 && nonsensitive(output.finance_db_oneshot_check_run == null)
    error_message = "Disabled must create nothing and output null."
  }
}

run "oneshot_enabled_is_one_task_definition" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.finance_db_oneshot) == 1
    error_message = "Enabled must create exactly one task definition."
  }
  assert {
    condition     = aws_ecs_task_definition.finance_db_oneshot[0].execution_role_arn == "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution" && aws_ecs_task_definition.finance_db_oneshot[0].task_role_arn == null && jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].logConfiguration.options["awslogs-group"] == "/ecs/ranikun-finance-dev-api"
    error_message = "The existing Finance execution role and log group are reused, and there is no task role."
  }
  assert {
    condition     = aws_ecs_task_definition.finance_db_oneshot[0].skip_destroy == false
    error_message = "Turning the check off must deregister the task definition."
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].secrets[*].valueFrom == ["arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:username::", "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:password::"] && length([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e if contains(["PGUSER", "PGPASSWORD"], e.name)]) == 0 && !strcontains(jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].command[2], "PGPASSWORD") && !strcontains(jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].command[2], "PGUSER")
    error_message = "The credential is a reference only and the command never touches it."
  }
  assert {
    condition     = startswith([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], "START TRANSACTION READ ONLY; ") && strcontains([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], "SET LOCAL ROLE pg_read_all_data; DO $gate$") && endswith([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], "; COMMIT;") && length(regexall("SET (LOCAL )?ROLE|RESET|SESSION AUTHORIZATION|READ WRITE", [for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 1
    error_message = "One read-only transaction that is lowered to pg_read_all_data before the gate and never raised again."
  }
  assert {
    condition     = strcontains([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], "VALUES ('1', 1099700561), ('2', -1888573139), ('3', -2035693257), ('4', 364885604), ('5', 882677658))")
    error_message = "The expected list must contain V1..V5 with the agreed checksums."
  }
  assert {
    condition     = length(regexall("FROM finance[.]", [for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 1 && strcontains([for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], " FROM finance.flyway_schema_history)")
    error_message = "The only table read is the Flyway history."
  }
  assert {
    condition     = join(",", [for e in jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].environment : e.value if contains(["PGCONNECT_TIMEOUT", "PGOPTIONS", "PGSSLMODE"], e.name)]) == "verify-full,60,-c default_transaction_read_only=on -c search_path=pg_catalog"
    error_message = "verify-full, 60 seconds, read-only by default and only pg_catalog on the search path."
  }
}

run "oneshot_requires_every_input" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
    }
  }
  expect_failures = [aws_ecs_task_definition.finance_db_oneshot]
}

run "oneshot_rejects_another_role" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/another-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_db_oneshot_check]
}

run "oneshot_rejects_another_secret" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/other-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_db_oneshot_check]
}

run "oneshot_rejects_another_log_group" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/other"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_db_oneshot_check]
}

run "oneshot_rejects_bad_schema" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance; drop schema x"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_db_oneshot_check]
}

# An image passed as input must be ignored: the image receives the admin credential.
run "oneshot_image_cannot_be_replaced" {
  command = plan
  variables {
    finance_db_oneshot_check_enabled = true
    finance_db_oneshot_check = {
      image              = "attacker.example/psql@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      schema_name        = "finance"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.finance_db_oneshot[0].container_definitions)[0].image == "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
    error_message = "The image is fixed in the code."
  }
}
