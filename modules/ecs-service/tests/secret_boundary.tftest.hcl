# RPL-649 secret boundary tests for the ECS service module. Mock provider only: no AWS calls.
# Accept runs use one scope and matching IAM. Each reject run breaks one rule, so it fails for that rule only.
# Example account 111122223333 and 999999999999 are documentation values, not real accounts.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  name                   = "test-dev-carelog"
  region                 = "ap-northeast-2"
  cluster_arn            = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  vpc_id                 = "vpc-0123456789abcdef0"
  private_subnet_ids     = ["subnet-0123456789abcdef0"]
  namespace_id           = "ns-0123456789abcdef0"
  image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/carelog@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/carelog"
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
  tags                   = {}
}

# ---- Accept runs

# No scope input: the module behaves as before (regression guard). Secret names are not checked.
run "no_scope_keeps_current_behaviour" {
  command = plan

  variables {
    secrets               = { DB_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:anything-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:anything-AbCdEf"]
  }

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.baseline.container_definitions)[0].secrets) == 1
    error_message = "Without a scope the container keeps its declared secret."
  }
}

# Own service path in the scope, IAM equal to the declared set.
run "accept_own_service_secret" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets = {
      DB_USER = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf"
    }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf"]
  }
}

# A JSON key suffix (ECS form name:key::) is accepted; the IAM resource is the base ARN.
run "accept_json_key_suffix_with_base_iam" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets = {
      DB_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-AbCdEf:password::"
    }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-AbCdEf"]
  }
}

# A shared secret outside the prefix is accepted only as an exact base ARN with a reason.
run "accept_listed_shared_exception" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform/jwt-signing-AbCdEf" = "Shared trusted-context signing key (Owner list)"
      }
    }
    secrets = {
      JWT_KEY = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform/jwt-signing-AbCdEf:key::"
    }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform/jwt-signing-AbCdEf"]
  }
}

# The Tunnel token counts as a declared secret of the task (sidecar), so the IAM set must include it.
run "accept_tunnel_token_counted_in_iam" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tunnel-AbCdEf"
    }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tunnel-AbCdEf"]
  }
}

# SSM form (for the future SSM reference path): own service parameter path is accepted.
run "accept_own_ssm_parameter" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets = {
      FLAG = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/carelog/flag"
    }
    execution_secret_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/carelog/flag"]
  }
}

# ---- Reject runs: scope ARN rules

# Another service's path (finance) is rejected.
run "reject_other_service_path" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Prefix look-alike: carelog-x is not carelog (trailing slash in the prefix).
run "reject_prefix_lookalike_service" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-x/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog-x/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Other environment path (prod) is rejected.
run "reject_other_environment_path" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:prod/carelog/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:prod/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Other AWS account is rejected (documentation account 999999999999).
run "reject_other_account" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:dev/carelog/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:dev/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Region outside the scope is rejected.
run "reject_other_region" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:us-east-1:111122223333:secret:dev/carelog/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:us-east-1:111122223333:secret:dev/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Other partition is rejected.
run "reject_other_partition" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws-cn:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-AbCdEf" }
    execution_secret_arns = ["arn:aws-cn:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A wildcard in the name is rejected.
run "reject_wildcard_in_name" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db*-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db*-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A dot-dot segment that climbs to another service is rejected.
run "reject_dot_dot_traversal" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/../finance/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/../finance/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A single-dot segment is rejected.
run "reject_single_dot_segment" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/./db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/./db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A double slash in the name is rejected.
run "reject_double_slash" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog//db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog//db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# Case differs from the scope (Dev vs dev): rejected.
run "reject_case_difference" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:Dev/carelog/db-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:Dev/carelog/db-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# An empty name segment (nothing between the prefix and the suffix) is rejected.
run "reject_empty_name_segment" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A name without the six-character Secrets Manager suffix is rejected.
run "reject_missing_random_suffix" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# SSM parameter outside the own service path is rejected.
run "reject_ssm_other_service_path" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { X = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/finance/flag" }
    execution_secret_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/finance/flag"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# ---- Reject runs: exception list and scope input validation

# A shared exception without a reason is rejected by validation.
run "reject_exception_without_reason" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform/jwt-signing-AbCdEf" = ""
      }
    }
  }

  expect_failures = [var.secret_scope]
}

# A wildcard exception is rejected by validation (exact ARNs only).
run "reject_exception_wildcard" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/platform/*" = "wildcard"
      }
    }
  }

  expect_failures = [var.secret_scope]
}

# Bad account id in the scope is rejected by validation.
run "reject_scope_bad_account" {
  command = plan

  variables {
    secret_scope = { account_id = "1111", region = "ap-northeast-2", environment = "dev", service = "carelog" }
  }

  expect_failures = [var.secret_scope]
}

# Service name with a slash (path injection) is rejected by validation.
run "reject_scope_service_with_slash" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog/x" }
  }

  expect_failures = [var.secret_scope]
}

# ---- Reject runs: declared set must equal the IAM set

# IAM grants a secret that no container declares.
run "reject_iam_extra_secret" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets      = { DB_USER = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf" }
    execution_secret_arns = [
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf",
      "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/extra-AbCdEf",
    ]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# A container declares a secret that IAM does not grant.
run "reject_iam_missing_secret" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { DB_USER = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf" }
    execution_secret_arns = []
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# An IAM entry that still carries a JSON key suffix is rejected (IAM must name the base secret).
run "reject_iam_entry_with_key_suffix" {
  command = plan

  variables {
    secret_scope          = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    secrets               = { DB_USER = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf:user::" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/db-user-AbCdEf:user::"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}

# ---- Follow-up: shared exceptions must match the scope's account, region, partition and environment prefix.
run "reject_exception_other_account" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:dev/platform/jwt-signing-AbCdEf" = "other account"
      }
    }
  }

  expect_failures = [var.secret_scope]
}

run "reject_exception_other_region" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:us-east-1:111122223333:secret:dev/platform/jwt-signing-AbCdEf" = "other region"
      }
    }
  }

  expect_failures = [var.secret_scope]
}

run "reject_exception_other_environment" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:prod/platform/jwt-signing-AbCdEf" = "other environment"
      }
    }
  }

  expect_failures = [var.secret_scope]
}

run "accept_exception_under_ranikun_env_prefix" {
  command = plan

  variables {
    secret_scope = {
      account_id  = "111122223333"
      region      = "ap-northeast-2"
      environment = "dev"
      service     = "carelog"
      shared_exceptions = {
        "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/hmac-AbCdEf" = "identity HMAC key (Owner list)"
      }
    }
    secrets               = { HMAC = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/hmac-AbCdEf" }
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/hmac-AbCdEf"]
  }
}

# ---- Follow-up: secrets named inside additional_containers (carelog TLS bundle, sidecar) are declared and checked.
run "accept_additional_container_secret_in_scope" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    additional_containers = [{
      name      = "tls-init"
      image     = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/tls-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      essential = false
      secrets   = [{ name = "TLS_BUNDLE_JSON", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle-AbCdEf" }]
    }]
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/carelog/tls-bundle-AbCdEf"]
  }

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.baseline.container_definitions)) == 2
    error_message = "The additional container must be in the task definition."
  }
}

run "reject_additional_container_secret_other_service" {
  command = plan

  variables {
    secret_scope = { account_id = "111122223333", region = "ap-northeast-2", environment = "dev", service = "carelog" }
    additional_containers = [{
      name      = "tls-init"
      image     = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/tls-init@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
      essential = false
      secrets   = [{ name = "TLS_BUNDLE_JSON", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/tls-bundle-AbCdEf" }]
    }]
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/tls-bundle-AbCdEf"]
  }

  expect_failures = [aws_ecs_task_definition.baseline]
}
