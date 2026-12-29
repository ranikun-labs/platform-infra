# RPL-633: the MCP role may call one document hub alias, behind a switch. Mock provider, plan only. No AWS call.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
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
    condition     = length(aws_iam_role_policy.u10_lambda) == 0 && !strcontains(join("", values(output.u10_lambda_policy_json)), "lambda:InvokeFunction")
    error_message = "The default must create no role policy and grant no invoke."
  }
  assert {
    condition     = jsonencode([for s in jsondecode(output.u10_lambda_policy_json["mcp_resource"]).Statement : s.Sid]) == jsonencode(["OwnLogGroupWrite", "AccountStatusGetOnly", "OauthStateGetAccessTokenAndGrantKeys"])
    error_message = "With the switch off the MCP policy must keep its three statements."
  }
}

run "switch_alone_creates_nothing" {
  command = plan

  variables {
    mcp_document_hub_invoke_enabled = true
  }

  assert {
    condition     = length(aws_iam_role.u10_lambda) + length(aws_iam_role_policy.u10_lambda) == 0
    error_message = "The invoke switch must not create the MCP role."
  }
}

run "exact_mcp_alias" {
  command = plan

  variables {
    mcp_document_hub_invoke_enabled       = true
    u10_lambda_roles_enabled              = { mcp_resource = true }
    lambda_permissions_boundary_arn       = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    mcp_resource_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-mcp-resource"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement[3] == jsondecode(jsonencode({
      Sid      = "DocumentHubMcpAliasInvoke"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:mcp"]
    }))
    error_message = "The MCP role may invoke only the mcp alias of the document hub."
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement) == 4 && alltrue([for k, p in output.u10_lambda_policy_json : k == "mcp_resource" || !strcontains(p, "lambda:InvokeFunction")])
    error_message = "Only one statement is added, and only to the MCP role."
  }
}

run "default_keeps_the_shared_ceiling_and_grants_no_invoke" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { mcp_resource = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    error_message = "By default the MCP role must keep the shared ceiling (no change)."
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement) == 3 && !strcontains(aws_iam_role_policy.u10_lambda["mcp_resource"].policy, "lambda:InvokeFunction")
    error_message = "By default the MCP policy must keep its three statements and grant no invoke."
  }
}

run "switch_on_allows_only_the_mcp_alias" {
  command = plan

  variables {
    mcp_document_hub_invoke_enabled = true
    u10_lambda_roles_enabled        = { mcp_resource = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement : s.Resource if s.Sid == "DocumentHubMcpAliasInvoke"]) == jsonencode([["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:mcp"]])
    error_message = "With the switch on the MCP role may invoke exactly the mcp alias: no web alias, no bare function, no wildcard."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement : s if s.Sid == "DocumentHubMcpAliasInvoke"]) == 1
    error_message = "Exactly one invoke statement must be added to the MCP role."
  }
}

run "switch_on_uses_the_dedicated_ceiling_and_other_roles_stay_shared" {
  command = plan

  variables {
    mcp_document_hub_invoke_enabled = true
    u10_lambda_roles_enabled        = { mcp_resource = true, oauth = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-mcp-resource"
    error_message = "With the switch on, the MCP role must use the dedicated ceiling."
  }
  assert {
    condition     = aws_iam_role.u10_lambda["oauth"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    error_message = "Other roles must keep the shared ceiling."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.u10_lambda["oauth"].policy, "lambda:InvokeFunction")
    error_message = "The invoke grant must not reach the OAuth role."
  }
}

run "switch_off_restores_the_shared_ceiling_and_no_invoke" {
  command = plan

  variables {
    u10_lambda_roles_enabled        = { mcp_resource = true }
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    mcp_document_hub_invoke_enabled = false
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    error_message = "With the switch off the MCP role must return to the shared ceiling."
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.u10_lambda["mcp_resource"].policy).Statement) == 3 && !strcontains(aws_iam_role_policy.u10_lambda["mcp_resource"].policy, "lambda:InvokeFunction")
    error_message = "With the switch off the MCP policy must keep its three statements and no invoke."
  }
}

run "direct_ceiling_arn_wins_over_the_computed_one" {
  command = plan

  variables {
    mcp_document_hub_invoke_enabled       = true
    u10_lambda_roles_enabled              = { mcp_resource = true }
    lambda_permissions_boundary_arn       = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    mcp_resource_permissions_boundary_arn = "arn:aws:iam::999988887777:policy/dev-boundary/dev-platform-mcp-resource"
  }

  assert {
    condition     = aws_iam_role.u10_lambda["mcp_resource"].permissions_boundary == "arn:aws:iam::999988887777:policy/dev-boundary/dev-platform-mcp-resource"
    error_message = "A direct mcp_resource ceiling ARN must win over the computed one."
  }
}

