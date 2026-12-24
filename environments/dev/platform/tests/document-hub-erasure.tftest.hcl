# RPL-633: document hub erasure role. Mock provider, plan only. No AWS call.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  beta_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda"
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role.document_hub_erasure) + length(aws_iam_role_policy.document_hub_erasure) == 0 && output.document_hub_erasure_role_arn == null
    error_message = "The default must create no erasure role."
  }
}

run "exact_role" {
  command = plan

  variables {
    document_hub_erasure_role_enabled             = true
    document_hub_erasure_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_erasure_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-erasure"
  }

  assert {
    condition = jsondecode(aws_iam_role.document_hub_erasure[0].assume_role_policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "ApprovedRoleOnly"
        Effect    = "Allow"
        Principal = { AWS = ["arn:aws:iam::111122223333:role/example-operator"] }
        Action    = "sts:AssumeRole"
      }]
    })) && aws_iam_role.document_hub_erasure[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-erasure"
    error_message = "Only the approved role may assume the erasure role, and it must carry its boundary."
  }
  # Exact equality: any other action, table, index or key prefix fails here.
  assert {
    condition = jsondecode(aws_iam_role_policy.document_hub_erasure[0].policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "DocumentHubDescribeTable"
          Effect   = "Allow"
          Action   = ["dynamodb:DescribeTable"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        },
        {
          Sid      = "DocumentHubQueryAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:Query"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
          Condition = {
            "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
            StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
            Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false", "dynamodb:Select" = "false" }
          }
        },
        {
          Sid      = "DocumentHubDeleteAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:DeleteItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
        {
          Sid      = "DocumentHubCloseAccount"
          Effect   = "Allow"
          Action   = ["dynamodb:UpdateItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
      ]
    }))
    error_message = "The erasure role may use only what the tool needs on the document hub table."
  }
}

run "needs_a_trusted_role" {
  command = plan

  variables {
    document_hub_erasure_role_enabled             = true
    document_hub_erasure_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-erasure"
  }

  expect_failures = [aws_iam_role.document_hub_erasure]
}

run "needs_a_boundary" {
  command = plan

  variables {
    document_hub_erasure_role_enabled     = true
    document_hub_erasure_trusted_role_arn = "arn:aws:iam::111122223333:role/example-operator"
  }

  expect_failures = [aws_iam_role.document_hub_erasure]
}

run "rejects_another_account" {
  command = plan

  variables {
    document_hub_erasure_role_enabled             = true
    document_hub_erasure_trusted_role_arn         = "arn:aws:iam::000000000000:role/example-operator"
    document_hub_erasure_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-erasure"
  }

  expect_failures = [aws_iam_role.document_hub_erasure]
}

run "rejects_account_root" {
  command = plan

  variables {
    document_hub_erasure_trusted_role_arn = "arn:aws:iam::111122223333:root"
  }

  expect_failures = [var.document_hub_erasure_trusted_role_arn]
}

run "rejects_wildcard_role" {
  command = plan

  variables {
    document_hub_erasure_trusted_role_arn = "arn:aws:iam::111122223333:role/*"
  }

  expect_failures = [var.document_hub_erasure_trusted_role_arn]
}
