mock_provider "aws" {
  # Other modules in this root use policy documents; this mock only covers them. The Finance role task has none.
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

run "role_off_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.finance_runtime_db_role) == 0 && nonsensitive(output.finance_runtime_db_role_run == null)
    error_message = "Off must create nothing."
  }
}

run "role_create_is_one_task_with_exact_grants" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.finance_runtime_db_role) == 1 && aws_ecs_task_definition.finance_runtime_db_role[0].skip_destroy == false && aws_ecs_task_definition.finance_runtime_db_role[0].task_role_arn == null
    error_message = "One task definition, no task role, deregistered when off."
  }
  assert {
    condition     = [for l in split("\n", one([for e in jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].environment : e.value if e.name == "ROLE_SQL"])) : l if startswith(l, "GRANT ")] == ["GRANT CONNECT ON DATABASE app TO finance_runtime;", "GRANT USAGE ON SCHEMA finance TO finance_runtime;", "GRANT SELECT, INSERT, UPDATE ON finance.investment_journals TO finance_runtime;", "GRANT SELECT, INSERT ON finance.journal_idempotency_records TO finance_runtime;", "GRANT SELECT, INSERT ON finance.journal_retrospectives TO finance_runtime;", "GRANT SELECT, INSERT, UPDATE ON finance.journals TO finance_runtime;", "GRANT SELECT, INSERT, UPDATE ON finance.study_journals TO finance_runtime;", "GRANT SELECT, INSERT, DELETE ON finance.study_open_questions TO finance_runtime;"]
    error_message = "The grants are exactly this list: a change here is a privilege change."
  }
  assert {
    condition     = { for s in jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].secrets : s.name => s.valueFrom } == { PGUSER = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:username::", PGPASSWORD = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:password::", RUNTIME_USER = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf:username::", RUNTIME_PASSWORD = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf:password::" } && startswith(jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].image, "postgres@sha256:")
    error_message = "Credentials come from the two secrets only, and the image is pinned."
  }
}

run "role_drop_needs_no_runtime_secret" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "drop"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = ""
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].secrets) == 2 && strcontains(one([for e in jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].environment : e.value if e.name == "ROLE_SQL"]), "DROP ROLE finance_runtime;") && !strcontains(one([for e in jsondecode(aws_ecs_task_definition.finance_runtime_db_role[0].container_definitions)[0].environment : e.value if e.name == "ROLE_SQL"]), "GRANT ")
    error_message = "Drop uses the admin secret only and grants nothing."
  }
}

run "role_rejects_unknown_action" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "alter"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_rejects_another_admin_secret" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_rejects_admin_secret_as_runtime_secret" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_rejects_the_unknown_db_app_secret" {
  command = plan
  variables {
    finance_runtime_db_role = { runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-app-AbCdEf" }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_rejects_another_execution_role" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/other"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_rejects_sql_in_db_name" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app; DROP ROLE x"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/finance/db-runtime-AbCdEf"
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [var.finance_runtime_db_role]
}

run "role_create_requires_runtime_secret" {
  command = plan
  variables {
    finance_runtime_db_role = {
      action             = "create"
      db_host            = "finance-db.internal.example"
      db_name            = "app"
      admin_secret_arn   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      runtime_secret_arn = ""
      execution_role_arn = "arn:aws:iam::123456789012:role/ranikun-finance-dev-api-execution"
      log_group_name     = "/ecs/ranikun-finance-dev-api"
      security_group_id  = "sg-0123456789abcdef0"
    }
  }
  expect_failures = [aws_ecs_task_definition.finance_runtime_db_role[0]]
}
