# RPL-647: the function code (s3_bucket, s3_key, s3_object_version, source_code_hash) is owned by the release tool after
# the first creation. Mock provider only: no AWS calls. The lifecycle check reads the block text in main.tf.
mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/ranikun-finance-dev-lambda-exec"
    }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-finance-dev-lambda"
      version = "4"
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
  enabled                   = true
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

run "first_creation_uses_the_inputs" {
  command = plan

  assert {
    condition     = aws_lambda_function.this[0].s3_key == "finance/app.zip" && aws_lambda_function.this[0].source_code_hash == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    error_message = "The first creation must use artifact_s3_key and artifact_source_code_hash."
  }
}

run "function_block_ignores_release_owned_code" {
  command = plan

  assert {
    condition = (
      length(aws_lambda_function.this) == 1 && length(regexall("(?s)resource \"aws_lambda_function\" \"this\" \\{.*?\\n\\}\\n", file("main.tf"))) == 1 &&
      strcontains(one(regexall("(?s)resource \"aws_lambda_function\" \"this\" \\{.*?\\n\\}\\n", file("main.tf"))), "ignore_changes = [s3_bucket, s3_key, s3_object_version, source_code_hash]")
    )
    error_message = "The function block must ignore the release-owned code fields (RPL-647, docs/product-lambda.md 3절)."
  }
}

# RPL-647 (secret rotation follow-up): a first apply creates the function from the inputs; a later plan with a new
# key and hash keeps the first values in state (code is owned by the release tool). Mock provider: no AWS calls.
run "first_apply_creates_the_function_from_the_inputs" {
  command = apply

  assert {
    condition     = aws_lambda_function.this[0].s3_bucket == "artifact-bucket" && aws_lambda_function.this[0].s3_key == "finance/app.zip"
    error_message = "The first creation must use artifact_s3_bucket and artifact_s3_key."
  }
}

run "later_plan_with_new_key_and_hash_keeps_the_first_values" {
  command = plan

  variables {
    artifact_s3_key           = "finance/app-v2.zip"
    artifact_source_code_hash = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
  }

  assert {
    condition     = aws_lambda_function.this[0].s3_key == "finance/app.zip" && aws_lambda_function.this[0].source_code_hash == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    error_message = "A later plan must keep the first s3_key and source_code_hash (release tool owns the code)."
  }
}
