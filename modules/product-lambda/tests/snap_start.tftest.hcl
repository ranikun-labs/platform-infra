# RPL-641: the SnapStart block exists only when snap_start is true. Mock provider only: no AWS calls.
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

run "snap_start_off_has_no_block" {
  command = plan

  variables {
    snap_start                 = false
    snap_start_disabled_reason = "init reads secrets; reviewed by Owner"
  }

  assert {
    condition     = length(aws_lambda_function.this[0].snap_start) == 0
    error_message = "With SnapStart off there must be no snap_start block."
  }
}

run "snap_start_off_without_reason_fails" {
  command = plan

  variables {
    snap_start = false
  }

  expect_failures = [var.snap_start_disabled_reason]
}

run "snap_start_on_with_reason_fails" {
  command = plan

  variables {
    snap_start                 = true
    snap_start_disabled_reason = "should not be set when on"
  }

  expect_failures = [var.snap_start_disabled_reason]
}

run "snap_start_on_has_one_published_block" {
  command = plan

  variables {
    snap_start = true
  }

  assert {
    condition     = length(aws_lambda_function.this[0].snap_start) == 1 && aws_lambda_function.this[0].snap_start[0].apply_on == "PublishedVersions"
    error_message = "With SnapStart on there must be exactly one block, apply_on PublishedVersions."
  }

  assert {
    condition     = aws_lambda_function.this[0].publish == true
    error_message = "SnapStart on PublishedVersions needs published versions."
  }
}
