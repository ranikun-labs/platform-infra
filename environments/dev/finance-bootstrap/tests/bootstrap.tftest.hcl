# Real local computation of the policy documents (size checks), without any credential or account lookup.
provider "aws" {
  region                      = "ap-northeast-2"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = "true"
  skip_region_validation      = true
  access_key                  = "offline-test"
  secret_key                  = "offline-test"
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
    condition     = length(aws_service_discovery_service.finance) == 0 && length(aws_iam_role.apply) == 0 && length(aws_iam_policy.boundary_apply) == 0 && length(aws_iam_policy.boundary_execution) == 0 && output.boundary_arns == null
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
  assert {
    condition     = aws_service_discovery_service.finance[0].name == "ranikun-finance-dev-api" && aws_service_discovery_service.finance[0].dns_config[0].namespace_id == var.shared.namespace_id
    error_message = "The administrator must own the named service in the shared namespace."
  }
  assert {
    condition = !anytrue([for st in data.aws_iam_policy_document.apply_grants.statement :
      anytrue([for action in st.actions : contains(["servicediscovery:CreateService", "servicediscovery:UpdateService", "servicediscovery:DeleteService", "servicediscovery:TagResource", "servicediscovery:UntagResource"], action)])
    ])
    error_message = "Finance apply must not have Cloud Map write actions."
  }
  # Role lifecycle is bootstrap-only: no Allow grants CreateRole, DeleteRole, UpdateAssumeRolePolicy or boundary changes.
  assert {
    condition = !anytrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) :
      s.effect != "Deny" && anytrue([for a in s.actions : contains(["iam:CreateRole", "iam:DeleteRole", "iam:UpdateAssumeRolePolicy", "iam:PutRolePermissionsBoundary", "iam:DeleteRolePermissionsBoundary", "iam:TagRole", "iam:UntagRole"], a)])
    ])
    error_message = "The apply role must not be granted any role lifecycle, trust or boundary-change action."
  }
  assert {
    condition = anytrue([for s in data.aws_iam_policy_document.apply_denies.statement :
      s.effect == "Deny" && contains(s.actions, "iam:CreateRole") && contains(s.actions, "iam:DeleteRole") && contains(s.actions, "iam:UpdateAssumeRolePolicy") && contains(s.actions, "iam:PutRolePermissionsBoundary")
    ])
    error_message = "CreateRole, DeleteRole, UpdateAssumeRolePolicy and boundary changes must be explicitly denied to the apply role."
  }
  # No Allow grants any boundary write, even through a wildcard resource.
  assert {
    condition = alltrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) :
      s.effect == "Deny" || !anytrue([for a in s.actions : contains(["iam:CreatePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:TagPolicy", "iam:UntagPolicy", "iam:DeleteRolePermissionsBoundary", "iam:*", "*"], a)])
    ])
    error_message = "The apply role must not be allowed any boundary write, boundary removal, iam:* or *. Escalation path: boundary rewrite -> inline * -> task run."
  }
  # Explicit denies exist for boundary tampering and boundary removal.
  assert {
    condition = anytrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) :
      s.effect == "Deny" && contains(s.actions, "iam:CreatePolicyVersion") && contains(s.actions, "iam:SetDefaultPolicyVersion") && contains(s.resources, "arn:aws:iam::111122223333:policy/dev-boundary/*")
      ]) && anytrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) :
      s.effect == "Deny" && contains(s.actions, "iam:DeleteRolePermissionsBoundary")
    ])
    error_message = "Explicit Deny statements for boundary tampering and boundary removal are required."
  }
  # Write actions on Finance roles never use a wildcard resource.
  assert {
    condition = alltrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) :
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

# IAM quotas (non-whitespace characters): managed policy 6,144; role inline policies 10,240 in total.
run "policy_document_quotas" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = length(replace(data.aws_iam_policy_document.apply_boundary.json, "/\\s/", "")) <= 6144
    error_message = "The apply role's managed boundary exceeds the 6,144-character managed policy quota."
  }
  assert {
    condition     = length(replace(data.aws_iam_policy_document.apply.json, "/\\s/", "")) <= 10240
    error_message = "The apply role's inline grant set exceeds the 10,240-character role inline policy quota."
  }
  assert {
    condition     = length(replace(data.aws_iam_policy_document.boundary_execution.json, "/\\s/", "")) <= 6144 && length(replace(data.aws_iam_policy_document.boundary_task.json, "/\\s/", "")) <= 6144
    error_message = "A Finance boundary exceeds the managed policy quota."
  }
}

# The boundary must not be narrower than the inline grant set: every grant service has its boundary counterpart.
run "boundary_covers_inline_grants" {
  command = plan

  variables {
    enabled = true
  }

  # Resource-level coverage: each inline grant resource matches a coarse-boundary Allow resource pattern.
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply_grants.statement :
      s.effect == "Deny" || alltrue([for r in s.resources :
        anytrue([for c in flatten([for bs in data.aws_iam_policy_document.apply_boundary_coarse.statement : tolist(bs.resources)]) :
          can(regex("^${replace(replace(c, ".", "\\."), "*", ".*")}$", r))
        ])
      ])
    ])
    error_message = "Every inline grant resource must be covered by a coarse-boundary resource pattern."
  }
  # Action-level coverage: each inline grant action matches at least one coarse-boundary Allow pattern (* = any run).
  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.apply_grants.statement :
      s.effect == "Deny" || alltrue([for a in s.actions :
        anytrue([for b in flatten([for bs in data.aws_iam_policy_document.apply_boundary_coarse.statement : [for x in bs.actions : x]]) :
          can(regex("^${replace(b, "*", ".*")}$", a))
        ])
      ])
    ])
    error_message = "Every inline grant action must match a coarse-boundary Allow pattern."
  }
}

# Trust changes belong to bootstrap: the apply role has no UpdateAssumeRolePolicy grant, and it is explicitly denied.
run "apply_role_cannot_change_trust" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = !anytrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) : s.effect != "Deny" && contains(s.actions, "iam:UpdateAssumeRolePolicy")]) && anytrue([for s in concat(data.aws_iam_policy_document.apply_grants.statement, data.aws_iam_policy_document.apply_iam.statement, data.aws_iam_policy_document.apply_denies.statement) : s.effect == "Deny" && contains(s.actions, "iam:UpdateAssumeRolePolicy")])
    error_message = "UpdateAssumeRolePolicy must not be granted to the apply role and must be explicitly denied."
  }
  assert {
    condition     = !anytrue([for s in data.aws_iam_policy_document.apply_boundary_coarse.statement : contains(s.actions, "iam:UpdateAssumeRolePolicy")])
    error_message = "The coarse boundary must not allow UpdateAssumeRolePolicy."
  }
}

# The ECS CreateService grant carries the family revision condition (cannot create a service with other revisions).
run "create_service_is_family_scoped" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition = anytrue([for s in data.aws_iam_policy_document.apply_grants.statement :
      contains(s.actions, "ecs:CreateService") && try(tolist(s.condition)[0].variable == "ecs:task-definition" && tolist(s.condition)[0].test == "ArnLike", false)
    ])
    error_message = "ecs:CreateService must require the finance task-definition family."
  }
}

# The Finance roles are created by bootstrap with the Finance boundaries and the ECS-tasks trust (source conditions).
run "finance_roles_created_here_with_trust" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = aws_iam_role.finance_execution[0].name == "ranikun-finance-dev-api-execution" && aws_iam_role.finance_task[0].name == "ranikun-finance-dev-api-task"
    error_message = "Bootstrap must own the Finance execution and task roles under their reserved names."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.finance_task_trust.statement) == 1 && length([for p in data.aws_iam_policy_document.finance_task_trust.statement[0].principals : p if p.type == "Service" && contains(tolist(p.identifiers), "ecs-tasks.amazonaws.com")]) == 1 && length(data.aws_iam_policy_document.finance_task_trust.statement[0].principals) == 1
    error_message = "Finance role trust must be ECS tasks only."
  }
  assert {
    condition     = strcontains(jsonencode(data.aws_iam_policy_document.finance_task_trust.statement[0].condition), "\"aws:SourceAccount\"") && strcontains(jsonencode(data.aws_iam_policy_document.finance_task_trust.statement[0].condition), "\"111122223333\"")
    error_message = "Finance role trust must require aws:SourceAccount equal to the account."
  }
  assert {
    condition     = strcontains(jsonencode(data.aws_iam_policy_document.finance_task_trust.statement[0].condition), "\"aws:SourceArn\"")
    error_message = "Finance role trust must carry an aws:SourceArn condition."
  }
}

# RPL-636: optional SSM parameter reads on the Finance execution boundary. Empty list keeps the document unchanged.
run "ssm_empty_list_adds_no_statement" {
  command = plan

  variables {
    enabled = true
  }

  assert {
    condition     = !strcontains(data.aws_iam_policy_document.boundary_execution.json, "ssm:") && !strcontains(data.aws_iam_policy_document.boundary_execution.json, "PARAMETER_ARN")
    error_message = "With no SSM parameters listed, the execution boundary must contain no SSM or SSM-key statement."
  }
}

run "ssm_exact_arns_only" {
  command = plan

  variables {
    enabled = true
    execution_ssm_parameter_arns = [
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/platform-flag",
    ]
  }

  assert {
    condition     = toset([for s in jsondecode(data.aws_iam_policy_document.boundary_execution.json).Statement : s if s.Sid == "ReadFinanceSsmParameters"][0].Resource) == toset(var.execution_ssm_parameter_arns) && ([for s in jsondecode(data.aws_iam_policy_document.boundary_execution.json).Statement : s if s.Sid == "ReadFinanceSsmParameters"][0].Action == "ssm:GetParameters" || [for s in jsondecode(data.aws_iam_policy_document.boundary_execution.json).Statement : s if s.Sid == "ReadFinanceSsmParameters"][0].Action == ["ssm:GetParameters"])
    error_message = "The SSM read must be ssm:GetParameters on exactly the listed parameter ARNs."
  }
  assert {
    condition     = !strcontains(data.aws_iam_policy_document.boundary_execution.json, "PutParameter") && !strcontains(data.aws_iam_policy_document.boundary_execution.json, "GetParametersByPath") && !strcontains(data.aws_iam_policy_document.boundary_execution.json, "parameter/ranikun/dev/finance/*") && !strcontains(data.aws_iam_policy_document.boundary_execution.json, "\"ssm:GetParameter\"")
    error_message = "No Put, GetParametersByPath, singular GetParameter or path wildcard may appear in the boundary."
  }
  assert {
    condition     = toset([for s in jsondecode(data.aws_iam_policy_document.boundary_execution.json).Statement : s if s.Sid == "DecryptSsmParameterKeyViaSsm"][0].Condition.StringEquals["kms:EncryptionContext:PARAMETER_ARN"]) == toset(var.execution_ssm_parameter_arns) && [for s in jsondecode(data.aws_iam_policy_document.boundary_execution.json).Statement : s if s.Sid == "DecryptSsmParameterKeyViaSsm"][0].Condition.StringEquals["kms:ViaService"] == "ssm.ap-northeast-2.amazonaws.com"
    error_message = "KMS decrypt must be limited to SSM in this region and to the listed parameter ARNs via the encryption context."
  }
}

# Managed policy quota (6,144 non-whitespace characters) with the largest realistic list.
run "ssm_list_stays_within_managed_policy_quota" {
  command = plan

  variables {
    enabled = true
    execution_ssm_parameter_arns = [
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0001",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0002",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0003",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0004",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0005",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0006",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0007",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/db-app-password-0008",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/platform-flag-0001",
      "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/shared/platform-flag-0002",
    ]
  }

  assert {
    condition     = length(replace(data.aws_iam_policy_document.boundary_execution.json, "/\\s/", "")) <= 6144
    error_message = "The execution boundary with the SSM list exceeds the 6,144-character managed policy quota."
  }
}

run "reject_ssm_other_service" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/carelog/db-password"]
  }
  expect_failures = [var.execution_ssm_parameter_arns]
}

run "reject_ssm_production_path" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/prod/finance/db-password"]
  }
  expect_failures = [var.execution_ssm_parameter_arns]
}

run "reject_ssm_wildcard" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/*"]
  }
  expect_failures = [var.execution_ssm_parameter_arns]
}

run "reject_ssm_dot_dot" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/finance/../shared/flag"]
  }
  expect_failures = [var.execution_ssm_parameter_arns]
}

run "reject_ssm_other_region" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:us-east-1:111122223333:parameter/ranikun/dev/finance/db-password"]
  }
  expect_failures = [aws_iam_policy.boundary_execution]
}

run "reject_ssm_other_account" {
  command = plan

  variables {
    enabled                      = true
    execution_ssm_parameter_arns = ["arn:aws:ssm:ap-northeast-2:999999999999:parameter/ranikun/dev/finance/db-password"]
  }
  expect_failures = [aws_iam_policy.boundary_execution]
}
