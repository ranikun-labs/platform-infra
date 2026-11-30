mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  name                        = "ranikun-finance-dev-api"
  region                      = "ap-northeast-2"
  cluster_arn                 = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/dev-shared"
  vpc_id                      = "vpc-0123456789abcdef0"
  private_subnet_ids          = ["subnet-0123456789abcdef0"]
  namespace_id                = "ns-0123456789abcdef0"
  image                       = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ecr_repository_arn          = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
  container_port              = 8080
  cpu                         = 256
  memory                      = 512
  desired_count               = 0
  environment                 = {}
  secrets                     = {}
  execution_secret_arns       = []
  execution_kms_key_arns      = []
  health_check                = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
  log_retention_days          = 7
  tags                        = {}
  existing_execution_role_arn = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-execution"
  existing_task_role_arn      = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-task"
}

run "existing_roles_are_referenced_not_created" {
  command = plan

  assert {
    condition     = length(aws_iam_role.execution) == 0 && length(aws_iam_role.app) == 0
    error_message = "With existing role ARNs the module must not create roles."
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.baseline.container_definitions) != null && aws_ecs_task_definition.baseline.execution_role_arn == var.existing_execution_role_arn && aws_ecs_task_definition.baseline.task_role_arn == var.existing_task_role_arn
    error_message = "The task definition must use the supplied execution and task role ARNs."
  }
  assert {
    condition     = aws_iam_role_policy.execution.role == "ranikun-finance-dev-api-execution" && output.execution_role_arn == var.existing_execution_role_arn
    error_message = "The execution inline policy must attach to the existing execution role by name."
  }
}

run "roles_are_created_when_not_supplied" {
  command = plan

  variables {
    existing_execution_role_arn = null
    existing_task_role_arn      = null
  }

  assert {
    condition     = length(aws_iam_role.execution) == 1 && length(aws_iam_role.app) == 1
    error_message = "Without existing ARNs the module keeps creating its roles."
  }
}

run "existing_role_arn_must_be_role_arn" {
  command = plan

  variables {
    existing_task_role_arn = "arn:aws:iam::111122223333:policy/not-a-role"
  }
  expect_failures = [var.existing_task_role_arn]
}
