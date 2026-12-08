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
    db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
    jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
    subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
    security_group_id                  = "sg-0a1b2c3d"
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
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-0a1b2c3d"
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
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/other-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-0a1b2c3d"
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
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://u:p@host:5432/carelog"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-0a1b2c3d"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_single_subnet" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d"]
      security_group_id                  = "sg-0a1b2c3d"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway@sha256:90b1598d165bb4b77e33c449f4a940ab5334b2e5df3788d04e60ec54281f2a62"
    }
  }
  expect_failures = [var.migrate]
}

run "reject_bad_security_group" {
  command = plan
  variables {
    migrate = {
      db_cluster_identifier              = "dev-shared-aurora"
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-XYZ"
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
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-0a1b2c3d"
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
      db_admin_secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      jdbc_url                           = "jdbc:postgresql://dev-db.example.internal:5432/carelog?sslmode=verify-full"
      subnet_ids                         = ["subnet-0a1b2c3d", "subnet-1a2b3c4d"]
      security_group_id                  = "sg-0a1b2c3d"
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
      image_baseline                     = "flyway/flyway:10.20.1"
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
}
