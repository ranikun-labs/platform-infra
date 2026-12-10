mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}
variables {
  permissions_boundaries = {
    carelog = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy" }
  }
  # Test-only expected pattern; these are not observed minted application claims.
  github_oidc_subjects = {
    carelog = { publish = "repo:ranikun-labs@211108135/carelog-be@981081375:environment:dev-carelog-publish", deploy = "repo:ranikun-labs@211108135/carelog-be@981081375:environment:dev-carelog-deploy" }
  }
  aws_account_id           = "123456789012"
  aws_region               = "us-east-1"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  cluster_name             = "dev-shared"
  migrate = {
    db_cluster_identifier              = "dev-shared-aurora"
    db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
    jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
    schema                             = "carelog"
    execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
    image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
  }
}
run "release_contract" {
  command = plan
  assert {
    condition     = module.release["carelog"].ecs_service_name == "ranikun-carelog-dev-api"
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
    condition     = module.release["carelog"].ecr_repository_name == "ranikun/carelog/api"
    error_message = "ECR repository name mismatch."
  }
}

run "reject_bad_db_cluster_id" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "Bad_ID"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      schema                             = "carelog"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_wrong_secret_name" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/other-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      schema                             = "carelog"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_jdbc_with_password" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://u:p@host:5432/carelog"
      schema                             = "carelog"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}



run "reject_bad_boundary_arn" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      schema                             = "carelog"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:role/x"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_flyway_tag_only" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      schema                             = "carelog"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway:10.20.1"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_wrong_schema" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_secret_arn                      = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/carelog/migrate-db-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      schema                             = "public"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "migrate_task_contract" {
  command = plan
  assert {
    condition     = module.release["carelog"].ecs_service_name == "ranikun-carelog-dev-api"
    error_message = "Migrate changes must not rename the service."
  }
  assert {
    condition     = aws_ecs_task_definition.migrate.family == "dev-carelog-migrate"
    error_message = "Migrate task family mismatch."
  }
  assert {
    condition = alltrue([
      contains(jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment, { name = "FLYWAY_CONNECT_RETRIES", value = "10" }),
      contains(jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment, { name = "FLYWAY_CONNECT_RETRIES_INTERVAL", value = "5" }),
    ])
    error_message = "Migrate task must retry the first Aurora connection (Flyway connect retries 10 x 5s)."
  }
  assert {
    condition = alltrue([
      contains(jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment, { name = "FLYWAY_VALIDATE_ON_MIGRATE", value = "true" }),
      contains(jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment, { name = "FLYWAY_CLEAN_DISABLED", value = "true" }),
      contains(jsondecode(aws_ecs_task_definition.migrate.container_definitions)[0].environment, { name = "FLYWAY_OUT_OF_ORDER", value = "false" }),
    ])
    error_message = "Migrate task must keep Flyway validate-on-migrate=true, clean-disabled=true and out-of-order=false."
  }
}

# RPL-387 W1: one SSM parameter for the applied migration SHA. Terraform owns the name and type only; the value is
# ignored after create (lifecycle), so no real SHA is ever in Terraform state or code.
run "db_applied_sha_parameter_contract" {
  command = plan
  assert {
    condition     = aws_ssm_parameter.db_applied_sha.name == "/ranikun/dev/carelog/db-applied-sha"
    error_message = "The applied-SHA parameter name must be /ranikun/dev/carelog/db-applied-sha."
  }
  assert {
    condition     = aws_ssm_parameter.db_applied_sha.type == "String"
    error_message = "The applied-SHA parameter must be a String (not SecureString)."
  }
  assert {
    condition     = aws_ssm_parameter.db_applied_sha.value == "PLACEHOLDER-SEED-REQUIRED" && !can(regex("^[0-9a-f]{40}$", aws_ssm_parameter.db_applied_sha.value))
    error_message = "The seeded value must be a non-SHA placeholder. A real SHA must never be committed."
  }
}

# The grant is the carelog deployer role only, GetParameter and PutParameter, on exactly the parameter ARN.
run "db_applied_sha_deployer_grant_contract" {
  command = plan
  assert {
    condition     = aws_iam_role_policy.deployer_db_applied_sha.role == "ranikun-carelog-dev-api-github-deployer"
    error_message = "The applied-SHA grant must attach to the carelog deployer role only."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha.statement : s.actions])) == toset(["ssm:GetParameter", "ssm:PutParameter"])
    error_message = "The deployer grant must allow exactly ssm:GetParameter and ssm:PutParameter."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deployer_db_applied_sha.statement : s.resources])) == toset(["arn:aws:ssm:us-east-1:123456789012:parameter/ranikun/dev/carelog/db-applied-sha"])
    error_message = "The deployer grant must be scoped to exactly the carelog applied-SHA parameter ARN (no wildcard)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deployer_db_applied_sha.statement) == 1
    error_message = "The deployer grant must be a single statement."
  }
}
