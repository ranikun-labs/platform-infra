# RPL-643 mocked contract tests for the product Lambda module. Mock provider only: no AWS calls.
# Each reject run breaks one rule of an otherwise accepted setup, so it fails for that reason only.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/ranikun-finance-dev-lambda-exec"
    }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-finance-dev-lambda"
      version = "1"
    }
  }
  mock_resource "aws_lambda_alias" {
    defaults = {
      arn        = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-finance-dev-lambda:live"
      invoke_arn = "arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-finance-dev-lambda:live/invocations"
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
      arn = "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/ranikun-finance-dev-lambda"
    }
  }
}

variables {
  product                   = "finance"
  name                      = "ranikun-finance-dev-lambda"
  aws_region                = "ap-northeast-2"
  aws_account_id            = "111122223333"
  runtime                   = "java21"
  handler                   = "labs.ranikun.finance.lambda.StreamLambdaHandler::handleRequest"
  artifact_s3_bucket        = "artifact-bucket"
  artifact_s3_key           = "finance/app.zip"
  artifact_source_code_hash = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  permissions_boundary_arn  = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-execution"
  reserved_concurrency      = 10
  db_type                   = "postgresql"
  db_connection_limit       = 20
  secret_arns               = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf"]
  secret_delivery_ready     = true
  route_path_prefix         = "/finance/"
  db_pool_size              = 2
  vpc_subnet_ids            = ["subnet-0aaa1111"]
  vpc_security_group_ids    = ["sg-0bbb2222"]
  vpc_execution_policy_arn  = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
  route_keys                = ["GET /finance/journals/{journalId}", "POST /finance/journals/{journalId}/delete"]
  gateway_role_arn          = "arn:aws:iam::111122223333:role/ranikun-platform-dev-gateway"
}

run "disabled_creates_nothing" {
  command = plan

  variables {
    enabled = false
  }

  assert {
    condition     = length(aws_lambda_function.this) == 0 && length(aws_lambda_alias.live) == 0 && length(aws_iam_role.this) == 0 && length(aws_iam_role_policy.logs) == 0 && length(aws_iam_role_policy.secrets) == 0 && length(aws_cloudwatch_log_group.this) == 0 && length(aws_apigatewayv2_api.this) == 0 && length(aws_apigatewayv2_route.this) == 0 && length(aws_lambda_permission.api) == 0
    error_message = "With enabled = false (default) the module must create nothing."
  }
  assert {
    condition     = output.gateway_invoke_policy_json == null && output.api_endpoint == null
    error_message = "Disabled outputs must be null."
  }
}

run "enabled_is_iam_only_and_least_privilege" {
  command = apply

  variables {
    enabled = true
  }

  assert {
    condition     = length(aws_apigatewayv2_route.this) == 2 && alltrue([for r in aws_apigatewayv2_route.this : r.authorization_type == "AWS_IAM"])
    error_message = "Every route must use AWS_IAM authorization."
  }
  assert {
    condition     = !contains([for r in aws_apigatewayv2_route.this : r.route_key], "$default") && !contains([for r in aws_apigatewayv2_route.this : r.route_key], "ANY /finance/journals/{journalId}")
    error_message = "No $default or ANY route may exist."
  }
  assert {
    condition     = aws_apigatewayv2_integration.this[0].payload_format_version == "1.0" && aws_apigatewayv2_integration.this[0].integration_type == "AWS_PROXY"
    error_message = "Integration must be AWS_PROXY with payload format 1.0 (REST proxy events)."
  }
  assert {
    condition     = aws_lambda_function.this[0].publish == true && aws_lambda_function.this[0].runtime == "java21" && aws_lambda_function.this[0].memory_size == 1024 && aws_lambda_function.this[0].reserved_concurrent_executions == 10
    error_message = "Function must be published, java21, 1024 MB, with the reserved concurrency cap."
  }
  assert {
    condition     = length(aws_lambda_function.this[0].snap_start) == 1 && aws_lambda_function.this[0].snap_start[0].apply_on == "PublishedVersions"
    error_message = "SnapStart must be on by default (PublishedVersions block)."
  }
  assert {
    condition     = length(aws_lambda_function.this[0].vpc_config) == 1 && contains(aws_lambda_function.this[0].vpc_config[0].subnet_ids, "subnet-0aaa1111")
    error_message = "PostgreSQL stack must attach the VPC subnets (Aurora is private)."
  }
  assert {
    condition     = aws_lambda_alias.live[0].name == "live" && length(aws_lambda_permission.api) == 2 && alltrue([for p in aws_lambda_permission.api : p.qualifier == "live"])
    error_message = "API traffic must go through the live alias, and every permission must target it."
  }
  assert {
    condition     = alltrue([for p in aws_lambda_permission.api : p.principal == "apigateway.amazonaws.com" && p.source_arn != "*" && !strcontains(p.source_arn, "/*/*")])
    error_message = "Invoke permission must be principal apigateway.amazonaws.com with one exact route source each (no * principal, no full-API source)."
  }
  assert {
    condition     = aws_lambda_permission.api["GET /finance/journals/{journalId}"].source_arn == "arn:aws:execute-api:ap-northeast-2:111122223333:abc123/$default/GET/finance/journals/{journalId}"
    error_message = "Permission source ARN must be the route path as registered, with {journalId} kept literally."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.logs[0].policy, "\"*\"") && !strcontains(aws_iam_role_policy.logs[0].policy, "\"Resource\":\"*\"")
    error_message = "Logs policy must not contain a wildcard resource."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.secrets[0].policy, "\"*\"") && !strcontains(aws_iam_role_policy.secrets[0].policy, "\"Resource\":\"*\"")
    error_message = "Secrets policy must not contain a wildcard resource."
  }
  assert {
    condition     = aws_iam_role.this[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-execution"
    error_message = "The execution role must carry the existing dev-boundary."
  }
  assert {
    condition     = length(aws_iam_role_policy.dynamodb) == 0 && length(aws_iam_role_policy_attachment.vpc) == 1
    error_message = "No DynamoDB grant without a table ARN; the VPC managed policy is attached once, from vpc_execution_policy_arn."
  }
  assert {
    condition     = strcontains(output.gateway_invoke_policy_json, "execute-api:Invoke") && strcontains(output.gateway_invoke_policy_json, "arn:aws:execute-api:ap-northeast-2:111122223333:abc123/$default/GET/finance/journals/*\"") && strcontains(output.gateway_invoke_policy_json, "/$default/POST/finance/journals/*/delete\"") && !strcontains(output.gateway_invoke_policy_json, "{journalId}") && !strcontains(output.gateway_invoke_policy_json, "\"*\"")
    error_message = "Gateway invoke output must name each route with {name} slots replaced by * and no bare wildcard resource."
  }
}

run "other_product_secret_is_not_readable" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "connection_cap_exceeded_is_rejected" {
  command = plan

  variables {
    enabled              = true
    reserved_concurrency = 11
    db_connection_limit  = 21
  }

  expect_failures = [aws_lambda_function.this]
}

run "secret_delivery_not_ready_is_rejected" {
  command = plan

  variables {
    enabled               = true
    secret_delivery_ready = false
  }

  expect_failures = [aws_lambda_function.this]
}

run "vpc_without_owner_policy_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    vpc_execution_policy_arn = null
  }

  expect_failures = [aws_lambda_function.this]
}

run "wildcard_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["ANY /api/v1/finance/{proxy+}"]
  }

  expect_failures = [var.route_keys]
}

# RPL-643 review fix (MAJOR): environment is an allowlist of non-secret names, and values with credentials are rejected.
# Pre-fix evidence: at the previous HEAD, ENCRYPTION_KEY and DATABASE_URL (with credentials) and a credential URL on an
# otherwise allowed name were all accepted (the run reports "Missing expected failure").
run "environment_name_not_on_allowlist_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_UNLISTED_SETTING = "x" }
  }

  expect_failures = [aws_lambda_function.this]
}

run "encryption_key_name_is_rejected_by_name_check" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { ENCRYPTION_KEY = "x" }
  }

  expect_failures = [var.environment]
}

run "database_url_with_credentials_is_rejected_when_not_allowlisted" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { DATABASE_URL = "jdbc:postgresql://u:p@h/db" }
  }

  expect_failures = [var.environment]
}

run "allowlisted_name_with_url_password_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_DB_URL = "jdbc:postgresql://app:hunter2@db.internal:5432/finance" }
  }

  expect_failures = [var.environment]
}

run "allowlisted_name_with_jdbc_password_param_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_DB_URL = "jdbc:postgresql://db.internal:5432/finance?user=app&password=hunter2" }
  }

  expect_failures = [var.environment]
}

run "secret_looking_name_is_rejected_even_if_allowlisted" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_PASSWORD"]
    environment              = { FINANCE_DB_PASSWORD = "x" }
  }

  expect_failures = [var.environment]
}

run "allowlisted_plain_environment_is_accepted" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_DB_URL = "jdbc:postgresql://db.internal:5432/finance" }
  }

  assert {
    condition     = aws_lambda_function.this[0].environment[0].variables.FINANCE_DB_URL == "jdbc:postgresql://db.internal:5432/finance"
    error_message = "A non-secret allowlisted name with a credential-free value must pass."
  }
}

# RPL-643 review fix (minor): ARNs must match this stack's account and region, with no ?, *, .. or // characters.
run "secret_in_other_account_is_rejected" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/finance/db-AbCdEf"]
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "secret_in_other_region_is_rejected" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:us-east-1:111122223333:secret:ranikun/dev/finance/db-AbCdEf"]
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "secret_arn_with_question_mark_is_rejected" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-?bCdEf"]
  }

  expect_failures = [var.secret_arns]
}

run "secret_arn_with_dot_dot_is_rejected" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/../carelog/db-AbCdEf"]
  }

  expect_failures = [var.secret_arns]
}

run "dynamodb_table_in_other_account_is_rejected" {
  command = plan

  variables {
    enabled               = true
    db_type               = "dynamodb"
    secret_delivery_ready = true
    dynamodb_table_arns   = ["arn:aws:dynamodb:ap-northeast-2:999999999999:table/finance-dev-ledger"]
  }

  expect_failures = [aws_iam_role_policy.dynamodb]
}

run "dynamodb_table_in_other_region_is_rejected" {
  command = plan

  variables {
    enabled               = true
    db_type               = "dynamodb"
    secret_delivery_ready = true
    dynamodb_table_arns   = ["arn:aws:dynamodb:eu-west-1:111122223333:table/finance-dev-ledger"]
  }

  expect_failures = [aws_iam_role_policy.dynamodb]
}

run "dynamodb_arn_with_dot_dot_is_rejected" {
  command = plan

  variables {
    enabled             = true
    dynamodb_table_arns = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/finance..ledger"]
  }

  expect_failures = [var.dynamodb_table_arns]
}

run "dynamodb_step_reuses_the_same_module" {
  command = apply

  variables {
    enabled               = true
    db_type               = "dynamodb"
    db_connection_limit   = null
    secret_arns           = []
    dynamodb_table_arns   = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/finance-dev-ledger"]
    secret_delivery_ready = true
  }

  assert {
    condition     = length(aws_iam_role_policy.secrets) == 0 && length(aws_iam_role_policy.dynamodb) == 1
    error_message = "DynamoDB step: no secret grant, one exact-table grant."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.dynamodb[0].policy, "\"*\"") && strcontains(aws_iam_role_policy.dynamodb[0].policy, "table/finance-dev-ledger")
    error_message = "DynamoDB grant must name the exact table with no wildcard."
  }
}

# RPL-643 review fix (route paths): real Gateway-facing addresses, per-product prefix, one-segment {name} variables.
# Source ARN keeps the registered path (literal {name}); Gateway policy ARN replaces each {name} with *.
run "carelog_real_addresses_are_accepted" {
  command = apply

  variables {
    enabled           = true
    route_path_prefix = "/api/v1/"
    route_keys        = ["GET /api/v1/relations/{relationPublicId}/journals/{journalPublicId}", "POST /api/v1/relations/{relationPublicId}/journals"]
  }

  assert {
    condition     = aws_lambda_permission.api["GET /api/v1/relations/{relationPublicId}/journals/{journalPublicId}"].source_arn == "arn:aws:execute-api:ap-northeast-2:111122223333:abc123/$default/GET/api/v1/relations/{relationPublicId}/journals/{journalPublicId}"
    error_message = "Carelog permission source ARN must keep the registered path literally."
  }
  assert {
    condition     = strcontains(output.gateway_invoke_policy_json, "arn:aws:execute-api:ap-northeast-2:111122223333:abc123/$default/GET/api/v1/relations/*/journals/*\"") && strcontains(output.gateway_invoke_policy_json, "arn:aws:execute-api:ap-northeast-2:111122223333:abc123/$default/POST/api/v1/relations/*/journals\"")
    error_message = "Carelog Gateway policy ARNs must replace each {name} with *."
  }
}

run "route_under_other_prefix_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /api/v1/finance/health"]
  }

  expect_failures = [aws_lambda_function.this]
}

run "carelog_internal_route_is_rejected" {
  command = plan

  variables {
    enabled           = true
    route_path_prefix = "/api/v1/"
    route_keys        = ["GET /api/v1/internal/identity/claims"]
  }

  expect_failures = [aws_lambda_function.this]
}

run "prefix_without_trailing_slash_is_rejected" {
  command = plan

  variables {
    route_path_prefix = "finance"
  }

  expect_failures = [var.route_path_prefix]
}

run "proxy_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/{proxy+}"]
  }

  expect_failures = [var.route_keys]
}

run "trailing_slash_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/journals/"]
  }

  expect_failures = [var.route_keys]
}

run "empty_segment_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance//journals"]
  }

  expect_failures = [var.route_keys]
}

run "dot_dot_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/journals/../x"]
  }

  expect_failures = [var.route_keys]
}

run "star_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/journals/*"]
  }

  expect_failures = [var.route_keys]
}

run "default_token_route_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/$default"]
  }

  expect_failures = [var.route_keys]
}

run "path_variable_with_hyphen_is_rejected" {
  command = plan

  variables {
    enabled    = true
    route_keys = ["GET /finance/journals/{journal-id}"]
  }

  expect_failures = [var.route_keys]
}

# RPL-643 review fix (MINOR): URL passwords without a user name, and pwd= in JDBC style.
run "userless_url_password_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_DB_URL = "jdbc:postgresql://:hunter2@db.internal:5432/finance" }
  }

  expect_failures = [var.environment]
}

run "pwd_param_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_URL"]
    environment              = { FINANCE_DB_URL = "jdbc:postgresql://db.internal:5432/finance?user=app&pwd=hunter2" }
  }

  expect_failures = [var.environment]
}

# RPL-643 secret and Aurora wiring. Protected values are locations (ARN or ARN#key), never values.
run "protected_refs_and_pool_reach_the_environment" {
  command = apply

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf#password"
    }
  }

  assert {
    condition     = aws_lambda_function.this[0].environment[0].variables.SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE == "2" && aws_lambda_function.this[0].environment[0].variables.SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE == "0" && aws_lambda_function.this[0].environment[0].variables.SPRING_DATASOURCE_HIKARI_IDLE_TIMEOUT == "60000"
    error_message = "Pool size comes from db_pool_size; minimum idle is 0 so an idle instance holds no connection."
  }
  assert {
    condition     = jsondecode(aws_lambda_function.this[0].environment[0].variables.APP_PROTECTED_VALUE_REFS)["spring.datasource.password"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf#password"
    error_message = "APP_PROTECTED_VALUE_REFS must carry the location map exactly."
  }
}

run "kms_decrypt_only_on_the_exact_key_via_secrets_manager" {
  command = apply

  variables {
    enabled            = true
    secret_kms_key_arn = "arn:aws:kms:ap-northeast-2:111122223333:key/1a2b3c4d-1111-2222-3333-444455556666"
  }

  assert {
    condition     = strcontains(aws_iam_role_policy.secrets[0].policy, "kms:Decrypt") && strcontains(aws_iam_role_policy.secrets[0].policy, "key/1a2b3c4d-1111-2222-3333-444455556666") && strcontains(aws_iam_role_policy.secrets[0].policy, "kms:ViaService") && strcontains(aws_iam_role_policy.secrets[0].policy, "secretsmanager.ap-northeast-2.amazonaws.com")
    error_message = "KMS grant must be Decrypt on the exact key, conditioned on Secrets Manager in this region."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.secrets[0].policy, "\"*\"") && !strcontains(aws_iam_role_policy.secrets[0].policy, "\"Resource\":\"*\"")
    error_message = "Secrets and KMS policy must not contain a wildcard resource."
  }
}

run "kms_key_in_other_region_is_rejected" {
  command = plan

  variables {
    enabled            = true
    secret_kms_key_arn = "arn:aws:kms:us-east-1:111122223333:key/1a2b3c4d-1111-2222-3333-444455556666"
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "kms_alias_is_rejected" {
  command = plan

  variables {
    enabled            = true
    secret_kms_key_arn = "arn:aws:kms:ap-northeast-2:111122223333:alias/finance-secrets"
  }

  expect_failures = [var.secret_kms_key_arn]
}

run "pool_over_budget_is_rejected" {
  command = plan

  variables {
    enabled              = true
    reserved_concurrency = 10
    db_pool_size         = 3
    db_connection_limit  = 20
  }

  expect_failures = [aws_lambda_function.this]
}

run "pool_size_out_of_range_is_rejected" {
  command = plan

  variables {
    enabled      = true
    db_pool_size = 11
  }

  expect_failures = [var.db_pool_size]
}

run "postgresql_without_pool_size_is_rejected" {
  command = plan

  variables {
    enabled      = true
    db_pool_size = null
  }

  expect_failures = [aws_lambda_function.this]
}

run "postgresql_without_vpc_is_rejected" {
  command = plan

  variables {
    enabled        = true
    vpc_subnet_ids = []
  }

  expect_failures = [aws_lambda_function.this]
}

run "protected_ref_not_in_secret_arns_is_rejected" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf#password"
    }
  }

  expect_failures = [aws_lambda_function.this]
}

run "protected_ref_with_other_product_prefix_is_rejected" {
  command = plan

  variables {
    enabled     = true
    secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf"]
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/carelog/db-AbCdEf#password"
    }
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "protected_ref_with_wildcard_is_rejected" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/*"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_ref_with_dot_dot_is_rejected" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/../carelog/db-AbCdEf#password"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_ref_property_name_is_rejected" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "Bad Key!" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "generated_name_in_environment_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["APP_PROTECTED_VALUE_REFS"]
    environment              = { APP_PROTECTED_VALUE_REFS = "x" }
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf#password"
    }
  }

  expect_failures = [aws_lambda_function.this]
}

# Review round 1: reserved environment names are rejected even when no protected refs are set (red before fix).
run "reserved_name_without_refs_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["APP_PROTECTED_VALUE_REFS"]
    environment              = { APP_PROTECTED_VALUE_REFS = "x" }
  }

  expect_failures = [aws_lambda_function.this]
}

# Review round 1: pool names are reserved for every db_type, not only postgresql.
run "reserved_pool_name_on_non_postgresql_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    db_type                  = "none"
    environment_allowed_keys = ["SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE"]
    environment              = { SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE = "5" }
  }

  expect_failures = [aws_lambda_function.this]
}

# Review round 1: DynamoDB path has no VPC and no Hikari settings.
run "dynamodb_path_is_non_vpc_without_hikari_env" {
  command = apply

  variables {
    enabled                  = true
    db_type                  = "dynamodb"
    db_pool_size             = null
    dynamodb_table_arns      = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/finance-dev-ledger"]
    vpc_subnet_ids           = []
    vpc_security_group_ids   = []
    vpc_execution_policy_arn = null
  }

  assert {
    condition     = length(aws_lambda_function.this[0].vpc_config) == 0
    error_message = "DynamoDB path must not attach a VPC."
  }
  assert {
    condition     = length(try(aws_lambda_function.this[0].environment[0].variables, {})) == 0
    error_message = "DynamoDB path must not generate Hikari or protected-value environment names."
  }
  assert {
    condition     = length(aws_iam_role_policy.dynamodb) == 1
    error_message = "DynamoDB path must grant table access once."
  }
}

# Review round 1: no database path is non-VPC and generates no environment names.
run "none_path_is_non_vpc_and_generates_nothing" {
  command = apply

  variables {
    enabled                  = true
    db_type                  = "none"
    db_pool_size             = null
    vpc_subnet_ids           = []
    vpc_security_group_ids   = []
    vpc_execution_policy_arn = null
  }

  assert {
    condition     = length(aws_lambda_function.this[0].vpc_config) == 0
    error_message = "No-database path must not attach a VPC."
  }
  assert {
    condition     = length(try(aws_lambda_function.this[0].environment[0].variables, {})) == 0
    error_message = "No-database path must generate no environment names."
  }
}

# Round 2: credential-like names must be refused as plain environment even when on the allowlist.
run "gateway_secret_name_as_plain_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["GATEWAY_INTERNAL_SECRET"]
    environment              = { GATEWAY_INTERNAL_SECRET = "x" }
  }

  expect_failures = [var.environment]
}

run "trusted_context_secret_name_as_plain_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_TRUSTED_CONTEXT_SERVICE_SECRET"]
    environment              = { FINANCE_TRUSTED_CONTEXT_SERVICE_SECRET = "x" }
  }

  expect_failures = [var.environment]
}

run "jwt_key_name_as_plain_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["JWT_KEY"]
    environment              = { JWT_KEY = "x" }
  }

  expect_failures = [var.environment]
}

run "jwt_signing_key_name_as_plain_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["JWT_SIGNING_KEY"]
    environment              = { JWT_SIGNING_KEY = "x" }
  }

  expect_failures = [var.environment]
}

run "db_password_name_as_plain_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["FINANCE_DB_PASSWORD"]
    environment              = { FINANCE_DB_PASSWORD = "x" }
  }

  expect_failures = [var.environment]
}

# RPL-636: SSM protected-value references. Accepted forms get one exact read grant; the rest are refused.
run "ssm_reference_grants_only_the_named_parameter" {
  command = apply

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-password"
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadReferencedSsmParameters"]) == 1 && toset([for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadReferencedSsmParameters"][0].Resource) == toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-password"])
    error_message = "The SSM read grant must name exactly the referenced parameter ARN."
  }
  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadReferencedSsmParameters"][0].Action == toset(["ssm:GetParameters"]) || [for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadReferencedSsmParameters"][0].Action == ["ssm:GetParameters"]
    error_message = "The SSM grant must be ssm:GetParameters only."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.secrets[0].policy, "PutParameter") && !strcontains(aws_iam_role_policy.secrets[0].policy, "DeleteParameter") && !strcontains(aws_iam_role_policy.secrets[0].policy, "GetParametersByPath") && !strcontains(aws_iam_role_policy.secrets[0].policy, "\"ssm:GetParameter\"") && !strcontains(aws_iam_role_policy.secrets[0].policy, "parameter/ranikun/dev/finance/*")
    error_message = "No Put, Delete, GetParametersByPath, singular GetParameter, or path wildcard may appear in the policy."
  }
  assert {
    condition     = strcontains(aws_iam_role_policy.secrets[0].policy, "kms:EncryptionContext:PARAMETER_ARN") && strcontains(aws_iam_role_policy.secrets[0].policy, "ssm.ap-northeast-2.amazonaws.com")
    error_message = "KMS decrypt for the SSM key must be limited to SSM in this region and to the parameter's encryption context."
  }
}

run "mixed_references_keep_both_grants" {
  command = apply

  variables {
    enabled = true
    protected_value_refs = {
      "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf#password"
      "app.feature.flag"           = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/flag"
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadOwnProductSecretsOnly"]) == 1 && length([for s in jsondecode(aws_iam_role_policy.secrets[0].policy).Statement : s if s.Sid == "ReadReferencedSsmParameters"]) == 1
    error_message = "A mixed reference set must keep the Secrets Manager read grant and add the SSM grant."
  }
}

run "ssm_only_references_create_the_policy_without_secret_arns" {
  command = apply

  variables {
    enabled     = true
    db_type     = "none"
    secret_arns = []
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/flag"
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.secrets) == 1 && !strcontains(aws_iam_role_policy.secrets[0].policy, "secretsmanager:GetSecretValue")
    error_message = "SSM-only references must create the policy and must not grant any Secrets Manager read."
  }
}

run "no_ssm_reference_keeps_the_policy_free_of_ssm" {
  command = apply

  variables {
    enabled = true
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.secrets[0].policy, "ssm:") && !strcontains(aws_iam_role_policy.secrets[0].policy, "PARAMETER_ARN")
    error_message = "Without SSM references the secrets policy must contain no SSM statement."
  }
}

run "reject_ssm_other_product_path" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/carelog/flag"
    }
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "reject_ssm_other_environment_path" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/prod/finance/flag"
    }
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "reject_ssm_other_account" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:999999999999:parameter/ranikun/dev/finance/flag"
    }
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "reject_ssm_other_region" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:us-east-1:111122223333:parameter/ranikun/dev/finance/flag"
    }
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

run "reject_ssm_wildcard" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/*"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "reject_ssm_json_key_suffix" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/flag#key"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "reject_ssm_dot_dot" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/../carelog/flag"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "reject_ssm_double_slash" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance//flag"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "reject_ssm_question_mark" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/flag?x"
    }
  }

  expect_failures = [var.protected_value_refs]
}

run "reject_ssm_unprefixed_path" {
  command = plan

  variables {
    enabled = true
    protected_value_refs = {
      "app.feature.flag" = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/other/flag"
    }
  }

  expect_failures = [var.protected_value_refs]
}

# ---- Review fix (RPL-636 #149, before-enable): connection-changing protected names are rejected. Password attributes pass.
run "protected_name_datasource_url_is_rejected" {
  command = plan

  variables {
    protected_value_refs = { "spring.datasource.url" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_name_hikari_variant_is_rejected" {
  command = plan

  variables {
    protected_value_refs = { "spring.DataSource.hikari_maximum-pool-size" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_name_driver_variant_is_rejected" {
  command = plan

  variables {
    protected_value_refs = { "spring.datasource.driver-class-name" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_name_username_is_rejected" {
  command = plan

  variables {
    protected_value_refs = { "spring.datasource.username" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  expect_failures = [var.protected_value_refs]
}

run "protected_password_name_is_accepted" {
  command = plan

  variables {
    enabled              = true
    protected_value_refs = { "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  assert {
    condition     = aws_lambda_function.this[0].environment[0].variables.APP_PROTECTED_VALUE_REFS != null
    error_message = "A password attribute name must stay allowed."
  }
}

# ---- Review fix: db_type none must not carry DB-shaped environment names or DB-shaped protected names.
run "db_type_none_with_datasource_env_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    db_type                  = "none"
    db_pool_size             = null
    environment_allowed_keys = ["SPRING_DATASOURCE_URL"]
    environment              = { SPRING_DATASOURCE_URL = "jdbc:postgresql://db.example.internal:5432/app?sslmode=verify-full" }
  }

  expect_failures = [aws_lambda_function.this]
}

run "db_type_none_with_password_ref_is_rejected" {
  command = plan

  variables {
    enabled              = true
    db_type              = "none"
    db_pool_size         = null
    protected_value_refs = { "spring.datasource.password" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-AbCdEf" }
  }

  expect_failures = [aws_lambda_function.this]
}

# ---- Review fix: KMS key must be in this account (region was already checked).
run "secret_kms_key_in_other_account_is_rejected" {
  command = plan

  variables {
    enabled            = true
    secret_kms_key_arn = "arn:aws:kms:ap-northeast-2:999999999999:key/11111111-2222-3333-4444-555555555555"
  }

  expect_failures = [aws_iam_role_policy.secrets]
}

# ---- Review fix: pool size must be a whole number.
run "db_pool_size_fraction_is_rejected" {
  command = plan

  variables {
    enabled      = true
    db_pool_size = 2.5
  }

  expect_failures = [var.db_pool_size]
}

# RPL-636 IPv6 outbound switch (default off). Default-off run asserts no new argument and no new environment name.
run "ipv6_default_off_adds_nothing" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_lambda_function.this[0].vpc_config[0].ipv6_allowed_for_dual_stack != true
    error_message = "Default off must not set ipv6_allowed_for_dual_stack."
  }

  assert {
    condition     = lookup(aws_lambda_function.this[0].environment[0].variables, "AWS_USE_DUALSTACK_ENDPOINT", null) == null
    error_message = "Default off must not set AWS_USE_DUALSTACK_ENDPOINT."
  }
}

# Both settings together: the VPC argument and the SDK dual-stack name appear as a pair.
run "ipv6_on_sets_vpc_argument_and_dualstack_env" {
  command = plan

  variables {
    enabled             = true
    ipv6_egress_enabled = true
  }

  assert {
    condition     = aws_lambda_function.this[0].vpc_config[0].ipv6_allowed_for_dual_stack == true
    error_message = "ipv6_egress_enabled must set vpc_config.ipv6_allowed_for_dual_stack = true."
  }

  assert {
    condition     = aws_lambda_function.this[0].environment[0].variables.AWS_USE_DUALSTACK_ENDPOINT == "true"
    error_message = "ipv6_egress_enabled must set AWS_USE_DUALSTACK_ENDPOINT = \"true\"."
  }
}

# No VPC subnets: IPv6 outbound is refused (only VPC functions have it).
run "ipv6_on_without_vpc_is_rejected" {
  command = plan

  variables {
    enabled             = true
    ipv6_egress_enabled = true
    db_type             = "none"
    vpc_subnet_ids      = []
  }

  expect_failures = [aws_lambda_function.this]
}

# A product value cannot replace the module-owned dual-stack name, even with the switch on.
run "ipv6_env_name_override_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    ipv6_egress_enabled      = true
    environment_allowed_keys = ["AWS_USE_DUALSTACK_ENDPOINT"]
    environment              = { AWS_USE_DUALSTACK_ENDPOINT = "false" }
  }

  expect_failures = [aws_lambda_function.this]
}

# Default off also rejects a product value of the same name (reserved name, not a silent override).
run "ipv6_env_name_without_switch_is_rejected" {
  command = plan

  variables {
    enabled                  = true
    environment_allowed_keys = ["AWS_USE_DUALSTACK_ENDPOINT"]
    environment              = { AWS_USE_DUALSTACK_ENDPOINT = "true" }
  }

  expect_failures = [aws_lambda_function.this]
}
