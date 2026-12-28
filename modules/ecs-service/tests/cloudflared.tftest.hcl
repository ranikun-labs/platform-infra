mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333", arn = "arn:aws:sts::111122223333:assumed-role/test/test", user_id = "AROATEST" }
  }
}

variables {
  name                   = "test-dev-gateway"
  region                 = "ap-northeast-2"
  cluster_arn            = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  vpc_id                 = "vpc-0123456789abcdef0"
  private_subnet_ids     = ["subnet-0123456789abcdef0"]
  namespace_id           = "ns-0123456789abcdef0"
  image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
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

run "connector_is_opt_in" {
  command = plan

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.baseline.container_definitions)) == 1
    error_message = "A service without connector settings must keep only its application container."
  }
}

run "connector_uses_only_the_tunnel_secret_and_waits_for_gateway" {
  command = plan

  variables {
    assign_public_ip = true
    target_group_arn = null
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:test-tunnel-abcdef"
    }
  }

  assert {
    condition = aws_ecs_service.service.network_configuration[0].assign_public_ip && tolist(aws_ecs_service.service.network_configuration[0].subnets) == tolist(var.private_subnet_ids) && length(aws_ecs_service.service.load_balancer) == 0 && alltrue([
      for c in jsondecode(aws_ecs_task_definition.baseline.container_definitions) :
      c.name != "cloudflared" ? length(c.secrets) == 0 : (
        c.essential &&
        c.dependsOn[0].containerName == "test-dev-gateway" &&
        c.dependsOn[0].condition == "HEALTHY" &&
        length(c.secrets) == 1 &&
        c.secrets[0].name == "TUNNEL_TOKEN" &&
        c.secrets[0].valueFrom == var.cloudflared.token_secret_arn &&
        !contains(keys(c), "portMappings")
      )
    ]) && length(jsondecode(aws_ecs_task_definition.baseline.container_definitions)) == 2
    error_message = "The connector must wait for Gateway, use its dedicated token, and expose no port."
  }
}

# RPL-636: the Tunnel token may also be an SSM parameter of this stack's gateway path (no JSON key, no wildcard).
run "tunnel_token_may_be_an_ssm_parameter_of_this_stack" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/tunnel-token"
    }
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.baseline.container_definitions) :
      c.name != "cloudflared" ? true : c.secrets[0].valueFrom == "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/tunnel-token"
    ])
    error_message = "An SSM Tunnel token must be passed to the connector unchanged."
  }
}

run "tunnel_token_rejects_ssm_json_key_suffix" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/tunnel-token#key"
    }
  }

  expect_failures = [var.cloudflared]
}

run "tunnel_token_rejects_ssm_of_another_service" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/carelog/tunnel-token"
    }
  }

  expect_failures = [var.cloudflared]
}

run "ssm_parameter_in_another_account_is_refused_by_precondition" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:999988887777:parameter/ranikun/dev/gateway/tunnel-token"
    }
  }

  expect_failures = [aws_iam_role_policy.execution]
}

# RPL-636: path segments "." and ".." and a trailing "/" are refused; a plain nested name of this stack's path passes.
run "tunnel_token_accepts_nested_ssm_name_of_this_stack" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/tunnel/token-v2.a"
    }
  }
}

run "tunnel_token_rejects_ssm_dot_dot_segment" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/../shared/tunnel-token"
    }
  }

  expect_failures = [var.cloudflared]
}

run "tunnel_token_rejects_ssm_trailing_slash" {
  command = plan

  variables {
    cloudflared = {
      image              = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/cloudflared@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/cloudflared"
      token_secret_arn   = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/gateway/tunnel-token/"
    }
  }

  expect_failures = [var.cloudflared]
}
