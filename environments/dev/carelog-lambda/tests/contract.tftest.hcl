# RPL-643 root contract tests (mock provider, no AWS calls). Module internals are covered in modules/product-lambda/tests.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/ranikun-carelog-dev-lambda-exec"
    }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-carelog-dev-lambda"
      version = "1"
    }
  }
  mock_resource "aws_lambda_alias" {
    defaults = {
      arn        = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-carelog-dev-lambda:live"
      invoke_arn = "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-carelog-dev-lambda:live/invocations"
    }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      id            = "abc123"
      execution_arn = "arn:aws:execute-api:ap-northeast-2:111122223333:abc123"
      api_endpoint  = "https://abc123.execute-api.ap-northeast-2.amazonaws.com"
    }
  }
  mock_resource "aws_apigatewayv2_integration" {
    defaults = {
      id = "int123"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/ranikun-carelog-dev-lambda"
    }
  }
}

variables {
  aws_account_id            = "111122223333"
  artifact_s3_bucket        = "artifact-bucket"
  artifact_s3_key           = "carelog/app.zip"
  artifact_source_code_hash = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-execution"
  reserved_concurrency      = 10
  db_connection_limit       = 20
  route_keys                = ["GET /api/v1/relations/{relationPublicId}/journals/{journalPublicId}"]
  db_pool_size              = 2
  vpc_subnet_ids            = ["subnet-0aaa1111"]
  vpc_security_group_ids    = ["sg-0bbb2222"]
  vpc_execution_policy_arn  = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
  gateway_role_arn          = "arn:aws:iam::111122223333:role/ranikun-platform-dev-gateway"
  environment = {
    SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem"
  }
}

run "default_is_off" {
  command = plan

  assert {
    condition     = output.function_name == null && output.alias_arn == null && output.api_endpoint == null && output.gateway_invoke_policy_json == null
    error_message = "Default enabled = false must create nothing (null outputs)."
  }
}

run "enabled_names_the_carelog_function" {
  command = apply

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
  }

  assert {
    condition     = output.function_name == "ranikun-carelog-dev-lambda"
    error_message = "Carelog root must name ranikun-carelog-dev-lambda."
  }
}

run "rejects_bad_account_id" {
  command = plan

  variables {
    aws_account_id = "not-an-account"
  }

  expect_failures = [var.aws_account_id]
}

run "rejects_db_url_without_verify_full" {
  command = plan

  variables {
    enabled     = true
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=require&sslrootcert=/var/task/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_db_url_with_ecs_ca_path" {
  command = plan

  variables {
    enabled     = true
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/run/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_db_url_with_other_ca_path" {
  command = plan

  variables {
    enabled     = true
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/tmp/ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_postgresql_without_db_url" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = {}
  }

  expect_failures = [terraform_data.db_url_contract]
}

run "default_off_with_no_db_url_creates_nothing" {
  command = plan

  variables {
    enabled     = false
    environment = {}
  }

  assert {
    condition     = length(terraform_data.db_url_contract) == 0
    error_message = "Default off must create no URL-gate resource."
  }
}
run "rejects_duplicate_sslmode" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_duplicate_sslrootcert" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&sslrootcert=/var/task/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_sslfactory_bypass" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&sslfactory=org.postgresql.ssl.NonValidatingFactory" }
  }

  expect_failures = [var.environment]
}

run "rejects_uppercase_ssl_bypass" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&SSL=false" }
  }

  expect_failures = [var.environment]
}

run "rejects_double_question_mark" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    environment           = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full?sslrootcert=/var/task/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "allows_reordered_and_extra_allowed_keys" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?currentSchema=carelog&connectTimeout=10&ApplicationName=carelog-lambda&sslrootcert=/var/task/rds-ca.pem&sslmode=verify-full" }
  }
}

run "rejects_percent_encoded_key" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&%61pplicationName=x" }
  }

  expect_failures = [var.environment]
}

run "rejects_space_in_value" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&ApplicationName=my app" }
  }

  expect_failures = [var.environment]
}

run "rejects_unknown_key" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&loginTimeout=10" }
  }

  expect_failures = [var.environment]
}

run "rejects_multiple_hosts" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://a.example.internal:5432,b.example.internal:5432/finance?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem" }
  }

  expect_failures = [var.environment]
}

run "rejects_hash_in_value" {
  command = plan

  variables {
    enabled     = false
    environment = { SPRING_DATASOURCE_URL = "jdbc:postgresql://carelog-db.example.internal:5432/carelog?sslmode=verify-full&sslrootcert=/var/task/rds-ca.pem&ApplicationName=x#y" }
  }

  expect_failures = [var.environment]
}

run "ssm_reference_passes_through_the_root" {
  # The plan succeeding means the module accepted the SSM location (validation and policy preconditions).
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = true
    secret_arns           = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    protected_value_refs  = { "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/carelog/flag" }
  }

}
