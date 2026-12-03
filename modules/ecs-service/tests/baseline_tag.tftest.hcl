# The release workflow picks its base revision by this tag, so the tag must be on the baseline and must not
# replace caller-supplied tags. Mocked provider: no AWS calls.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  name                   = "test-dev-api"
  region                 = "ap-northeast-2"
  cluster_arn            = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  vpc_id                 = "vpc-0123456789abcdef0"
  private_subnet_ids     = ["subnet-0123456789abcdef0"]
  namespace_id           = "ns-0123456789abcdef0"
  image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/app"
  container_port         = 8080
  cpu                    = 256
  memory                 = 512
  desired_count          = 0
  environment            = {}
  secrets                = {}
  execution_secret_arns  = []
  execution_kms_key_arns = []
  health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
  log_retention_days     = 7
  tags                   = { "ranikun:env" = "dev" }
}

run "baseline_carries_terraform_source_tag_and_keeps_caller_tags" {
  command = plan

  assert {
    condition     = aws_ecs_task_definition.baseline.tags["ranikun:td-source"] == "terraform-baseline"
    error_message = "Baseline task definition must carry ranikun:td-source=terraform-baseline."
  }
  assert {
    condition     = aws_ecs_task_definition.baseline.tags["ranikun:env"] == "dev"
    error_message = "Caller tags must still be applied to the baseline task definition."
  }
}
