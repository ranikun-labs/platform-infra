mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  region         = "ap-northeast-2"
  aws_account_id = "111122223333"
  shared = {
    vpc_id       = "vpc-0123456789abcdef0"
    cluster_arn  = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/dev-shared"
    namespace_id = "ns-0123456789abcdef0"
  }
  finance_ecr_repository_arn = "arn:aws:ecr:ap-northeast-2:111122223333:repository/ranikun/finance/api"
  execution_secret_arns      = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/db-app-AbCdEf"]
  github_oidc_provider_arn   = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
  apply_oidc_subject         = "repo:example-owner@1000001/example-repo@2000002:environment:dev-finance-infra-apply"
}

run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.apply) == 0 && length(aws_iam_policy.boundary_apply) == 0 && length(aws_iam_policy.boundary_execution) == 0 && output.boundary_arns == null
    error_message = "With enabled = false (default) the bootstrap root must plan nothing."
  }
}

run "enabled_contract" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_iam_policy.boundary_execution[0].name == "ranikun-finance-dev-api-execution" && aws_iam_policy.boundary_execution[0].path == "/dev-boundary/" && aws_iam_policy.boundary_task[0].name == "ranikun-finance-dev-api-task" && aws_iam_policy.boundary_task[0].path == "/dev-boundary/"
    error_message = "Boundaries must use the live pattern policy/dev-boundary/<role-name>."
  }
  assert {
    condition = alltrue([for c in data.aws_iam_policy_document.apply_trust.statement[0].condition :
      !anytrue([for v in c.values : strcontains(v, "*")]) && (c.variable != "token.actions.githubusercontent.com:sub" || [for v in c.values : v] == ["repo:example-owner@1000001/example-repo@2000002:environment:dev-finance-infra-apply"])
    ])
    error_message = "The apply role must trust exactly the immutable environment subject (no wildcard)."
  }
  # Every CreateRole grant names one exact Finance role ARN and only that role's exact boundary.
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply.statement :
      !contains(s.actions, "iam:CreateRole") || try(
        length(s.resources) == 1 && (
          (tolist(s.resources)[0] == "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-execution" && tolist(s.condition)[0].values[0] == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-execution" && tolist(s.condition)[0].variable == "iam:PermissionsBoundary")
          || (tolist(s.resources)[0] == "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-task" && tolist(s.condition)[0].values[0] == "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-task" && tolist(s.condition)[0].variable == "iam:PermissionsBoundary")
      ), false)
    ])
    error_message = "iam:CreateRole must target exactly one of the two Finance role ARNs and require that role's exact boundary."
  }
  # No Allow grants any boundary write, even through a wildcard resource.
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply.statement :
      s.effect == "Deny" || !anytrue([for a in s.actions : contains(["iam:CreatePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:TagPolicy", "iam:UntagPolicy", "iam:DeleteRolePermissionsBoundary", "iam:*", "*"], a)])
    ])
    error_message = "The apply role must not be allowed any boundary write, boundary removal, iam:* or *. Escalation path: boundary rewrite -> inline * -> task run."
  }
  # Explicit denies exist for boundary tampering and boundary removal.
  assert {
    condition = anytrue([for s in data.aws_iam_policy_document.apply.statement :
      s.effect == "Deny" && contains(s.actions, "iam:CreatePolicyVersion") && contains(s.actions, "iam:SetDefaultPolicyVersion") && contains(s.resources, "arn:aws:iam::111122223333:policy/dev-boundary/*")
      ]) && anytrue([for s in data.aws_iam_policy_document.apply.statement :
      s.effect == "Deny" && contains(s.actions, "iam:DeleteRolePermissionsBoundary")
    ])
    error_message = "Explicit Deny statements for boundary tampering and boundary removal are required."
  }
  # Write actions on Finance roles never use a wildcard resource.
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply.statement :
      s.effect == "Deny" || !anytrue([for a in s.actions : startswith(a, "iam:") && !startswith(a, "iam:Get") && !startswith(a, "iam:List")]) || !contains(s.resources, "*")
    ])
    error_message = "IAM write actions must not use a wildcard resource."
  }
  assert {
    condition = alltrue([for d in [data.aws_iam_policy_document.boundary_execution, data.aws_iam_policy_document.boundary_task] :
      anytrue([for s in d.statement : s.effect == "Deny" && (contains(s.actions, "iam:*") || contains(s.actions, "*"))])
    ])
    error_message = "Both Finance boundaries must carry an explicit Deny on IAM (task boundary: Deny *)."
  }
  assert {
    condition     = length(aws_iam_role.apply[0].tags) > 0 && aws_iam_role.apply[0].name == "ranikun-finance-dev-infra-apply"
    error_message = "The apply role uses its reserved name and ownership tags."
  }
}

run "subject_must_be_immutable_form" {
  command = plan

  variables {
    enabled            = true
    apply_oidc_subject = "repo:example-owner/example-repo:environment:dev-finance-infra-apply"
  }
  expect_failures = [var.apply_oidc_subject]
}

run "subject_rejects_wildcard" {
  command = plan

  variables {
    enabled            = true
    apply_oidc_subject = "repo:example-owner@1000001/*@2000002:environment:dev-finance-infra-apply"
  }
  expect_failures = [var.apply_oidc_subject]
}

run "provider_must_match_exactly" {
  command = plan

  variables {
    enabled                  = true
    github_oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/example.invalid"
  }
  expect_failures = [var.github_oidc_provider_arn]
}

run "execution_secrets_reject_wildcards" {
  command = plan

  variables {
    enabled               = true
    execution_secret_arns = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/finance/*"]
  }
  expect_failures = [var.execution_secret_arns]
}
