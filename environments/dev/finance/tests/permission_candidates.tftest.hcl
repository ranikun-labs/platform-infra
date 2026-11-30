mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  region         = "ap-northeast-2"
  aws_account_id = "111122223333"
  shared = {
    vpc_id             = "vpc-0123456789abcdef0"
    private_subnet_ids = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
    cluster_arn        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
    namespace_id       = "ns-0123456789abcdef0"
  }
  gateway_security_group_id = "sg-0123456789abcdef0"
  preserve = {
    assign_public_ip                   = true
    execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-execution"
    task_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-task"
    assume_role_source_conditions      = true
  }
  runtime = {
    container_port         = 8080
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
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

run "candidates_off_create_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.apply) == 0 && length(aws_iam_policy.boundary_execution) == 0 && length(aws_iam_policy.boundary_apply) == 0 && output.permission_candidate_boundary_arns == null
    error_message = "With permission_candidates disabled (the default) no boundary policy or apply role may be planned."
  }
}

run "candidates_on_contract" {
  command = plan

  variables {
    permission_candidates = {
      enabled                  = true
      github_oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
      apply_oidc_subject       = "repo:ranikun-labs/platform-infra:environment:dev-finance-infra-apply"
    }
  }

  assert {
    condition     = aws_iam_policy.boundary_execution[0].path == "/dev-boundary/" && aws_iam_policy.boundary_execution[0].name == "ranikun-finance-dev-api-execution" && aws_iam_policy.boundary_task[0].name == "ranikun-finance-dev-api-task"
    error_message = "Finance boundaries must use the live pattern policy/dev-boundary/<role-name>."
  }
  assert {
    condition     = contains(flatten([for c in data.aws_iam_policy_document.apply_trust[0].statement[0].condition : c.values]), "repo:ranikun-labs/platform-infra:environment:dev-finance-infra-apply") && !anytrue([for c in data.aws_iam_policy_document.apply_trust[0].statement[0].condition : anytrue([for v in c.values : strcontains(v, "*")])])
    error_message = "The apply role must trust one exact, immutable environment subject with no wildcard."
  }
  assert {
    condition     = aws_iam_role.apply[0].name == "ranikun-finance-dev-infra-apply" && aws_iam_policy.boundary_apply[0].name == "ranikun-finance-dev-infra-apply"
    error_message = "The apply role and its boundary policy must use the reserved names. The boundary ARN is set from the policy and is known only after apply."
  }
  assert {
    condition     = length(one([for s in data.aws_iam_policy_document.apply.statement : s if s.sid == "FinanceRolesWithBoundaryOnly"]).condition) == 1 && toset(one([for c in one([for s in data.aws_iam_policy_document.apply.statement : s if s.sid == "FinanceRolesWithBoundaryOnly"]).condition : c if c.variable == "iam:PermissionsBoundary"]).values) == toset(["arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-execution", "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-task"])
    error_message = "Finance role writes must be conditioned on the two Finance boundaries (iam:PermissionsBoundary)."
  }
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply.statement :
      alltrue([for a in s.actions : a != "*" && !startswith(a, "iam:*") && !startswith(a, "*")])
    ])
    error_message = "The apply grant set must not contain wildcard actions."
  }
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply.statement :
      !anytrue([for r in s.resources : strcontains(r, "ranikun-finance-dev-infra-apply") || strcontains(r, "dev-boundary/ranikun-finance-dev-infra-apply")])
    ])
    error_message = "The apply role must not be able to change its own role or boundary."
  }
  assert {
    condition = alltrue([for d in [data.aws_iam_policy_document.boundary_execution, data.aws_iam_policy_document.boundary_task] :
      alltrue([for s in d.statement : alltrue([for a in s.actions : !startswith(a, "iam:") && !startswith(a, "ec2:") && a != "*"])])
    ])
    error_message = "Execution and task boundaries must not grant IAM, EC2 or wildcard actions."
  }
}

run "enabled_requires_provider" {
  command = plan

  variables {
    permission_candidates = { enabled = true, apply_oidc_subject = "repo:ranikun-labs/platform-infra:environment:dev-finance-infra-apply" }
  }
  expect_failures = [var.permission_candidates]
}

run "apply_subject_rejects_wildcard" {
  command = plan

  variables {
    permission_candidates = {
      enabled                  = true
      github_oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
      apply_oidc_subject       = "repo:ranikun-labs/*:environment:dev-finance-infra-apply"
    }
  }
  expect_failures = [var.permission_candidates]
}

run "apply_subject_requires_environment" {
  command = plan

  variables {
    permission_candidates = {
      enabled                  = true
      github_oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
      apply_oidc_subject       = "repo:ranikun-labs/platform-infra:ref:refs/heads/main"
    }
  }
  expect_failures = [var.permission_candidates]
}
