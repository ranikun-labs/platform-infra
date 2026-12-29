# RPL-641: the live alias is owned by the release tool after creation. Mock provider only: no AWS calls.
# Plan-time checks cannot see a later move by the release tool. The lifecycle check reads the block text in main.tf.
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

run "alias_block_has_its_own_ignore_changes" {
  command = plan

  assert {
    condition     = length(aws_lambda_alias.live) == 1 && length(regexall("(?s)resource \"aws_lambda_alias\" \"live\" \\{.*?\\n\\}\\n", file("main.tf"))) == 1 && strcontains(one(regexall("(?s)resource \"aws_lambda_alias\" \"live\" \\{.*?\\n\\}\\n", file("main.tf"))), "ignore_changes = [function_version]")
    error_message = "The live alias block must have its own lifecycle ignore_changes = [function_version] (RPL-641, docs/dev-lambda-release.md 12.8)."
  }
}

# Plan-only run first: with no state yet, the planned creation value shows what alias_version does at creation.
# Terraform 1.10 has no per-run state key, so this must come before the apply run below.
run "alias_points_at_pinned_version_at_creation" {
  command = plan

  variables {
    alias_version = "3"
  }

  assert {
    condition     = aws_lambda_alias.live[0].function_version == "3"
    error_message = "With alias_version set, the alias must be created on that version (creation only)."
  }
}

run "alias_points_at_newest_version_when_not_pinned" {
  command = apply

  assert {
    condition     = aws_lambda_alias.live[0].function_version == "4"
    error_message = "With alias_version null, the alias must be created on the newest published version."
  }
}
