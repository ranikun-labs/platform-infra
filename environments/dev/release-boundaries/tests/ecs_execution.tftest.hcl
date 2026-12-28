# RPL-636 ECS execution ceilings for SSM reads. Mocked, plan only. No AWS call.
# The eight release boundaries are import blocks (a mock provider cannot import them), so they are overridden here
# the same way as document_hub.tftest.hcl.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:sts::123456789012:assumed-role/test/test", id = "123456789012", user_id = "test" }
  }
}

override_resource {
  target = aws_iam_policy.publish["carelog"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["carelog"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["finance"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["finance"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["core"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["core"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["gateway"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["gateway"]
  values = { arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy" }
}

variables {
  aws_account_id        = "123456789012"
  aws_region            = "ap-northeast-2"
  cluster_name          = "dev-shared"
  db_cluster_identifier = "dev-shared-aurora"
}

# Switch off (default): nothing is created and every output is null.
run "off_by_default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 0
    error_message = "With ecs_execution_boundary_enabled = false (default), no ECS execution ceiling may be created."
  }

  assert {
    condition     = alltrue([for v in values(output.ecs_execution_boundary_arns) : v == null])
    error_message = "With the switch off, every ecs_execution_boundary_arns value must be null."
  }
}

# Switch on, with the full fixture. Each policy is compared character for character with the expected document.
run "on_four_ceilings_exact_policies" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns = [
          "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/enrollment-service-AbCdEf",
          "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/jwt-GhIjKl",
        ]
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service", "/ranikun/dev/shared/jwt-key"]
      }
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name = "ranikun/platform/gateway"
        log_group_name      = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names = ["/ranikun/dev/gateway/cloudflared"]
        kms_key_arn         = "arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"
      }
      migrate = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/dev-carelog-migrate"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names = []
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 4 && alltrue([for k in ["carelog", "core", "gateway", "migrate"] : aws_iam_policy.ecs_execution[k].path == "/dev-boundary/"])
    error_message = "Exactly four ceilings, each under /dev-boundary/."
  }

  assert {
    condition     = aws_iam_policy.ecs_execution["carelog"].name == "ranikun-carelog-dev-api-execution-ssm" && aws_iam_policy.ecs_execution["core"].name == "ranikun-platform-dev-core-execution-ssm" && aws_iam_policy.ecs_execution["gateway"].name == "ranikun-platform-dev-gateway-execution-ssm" && aws_iam_policy.ecs_execution["migrate"].name == "dev-carelog-migrate-execution-ssm"
    error_message = "Ceiling names must match the expected service names."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["carelog"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepository", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = ["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/api"] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-carelog-dev-api:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = [
          "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/enrollment-service-AbCdEf",
          "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/jwt-GhIjKl",
        ] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = [
          "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/carelog/enrollment-service",
          "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/shared/jwt-key",
        ] },
      ]
    })
    error_message = "carelog ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["core"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepository", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = ["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/core"] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-platform-dev-core:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/core/claims"] },
      ]
    })
    error_message = "core ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["gateway"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepository", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = ["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/gateway"] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-platform-dev-gateway:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/gateway/cloudflared"] },
        { Sid = "DecryptParameterKeyViaSsm", Effect = "Allow", Action = ["kms:Decrypt"], Resource = ["arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"], Condition = { StringEquals = { "kms:ViaService" = "ssm.ap-northeast-2.amazonaws.com" } } },
      ]
    })
    error_message = "gateway ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["migrate"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepository", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = ["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/api"] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/dev-carelog-migrate:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"] },
      ]
    })
    error_message = "migrate ceiling document differs from the expected document (exact comparison). It must have no SSM statement."
  }

  # ARN values are unknown at plan under the mock provider, so only the key set is checked here. The ARN-to-service
  # mapping is checked at apply time (runbook step a) and by reading the output expression.
  assert {
    condition     = length(output.ecs_execution_boundary_arns) == 4 && alltrue([for k in ["carelog", "core", "gateway", "migrate"] : contains(keys(output.ecs_execution_boundary_arns), k)])
    error_message = "The output must list exactly the four services."
  }
}

# Shape rules that hold for all four ceilings: no SSM GetParameter variants, no path wildcard, "*" only where AWS needs it,
# and the explicit Deny for iam and sts is present.
run "shape_rules_all_four" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/enrollment-service-AbCdEf"]
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name = "ranikun/platform/gateway"
        log_group_name      = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names = ["/ranikun/dev/gateway/cloudflared"]
        kms_key_arn         = "arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"
      }
      migrate = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/dev-carelog-migrate"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names = []
      }
    }
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : alltrue([for a in s.Action : !contains(["ssm:GetParameter", "ssm:GetParametersByPath", "ssm:GetParameterHistory", "ssm:PutParameter"], a)])])])
    error_message = "No ceiling may contain GetParameter, GetParametersByPath, GetParameterHistory or PutParameter."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : s.Resource == ["*"] ? contains(["EcrAuthToken", "DenyIamAndSts"], s.Sid) : true])])
    error_message = "Resource \"*\" is allowed only for ecr:GetAuthorizationToken and the iam/sts Deny."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : alltrue([for r in s.Resource : r == "*" || (!strcontains(r, "*") || endswith(r, ":*"))])])])
    error_message = "A wildcard may appear only as the bare \"*\" or as the log-stream suffix \":*\"."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : (!contains(s.Action, "ssm:GetParameters") || alltrue([for r in s.Resource : startswith(r, "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/")]))])])
    error_message = "ssm:GetParameters must name only exact parameters under ranikun/dev/."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : anytrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : s.Sid == "DenyIamAndSts" && s.Effect == "Deny" && contains(s.Action, "iam:*") && contains(s.Action, "sts:*")])])
    error_message = "Every ceiling must carry the explicit Deny for iam:* and sts:*."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["migrate"].policy, "ssm:") && !strcontains(aws_iam_policy.ecs_execution["migrate"].policy, "kms:")
    error_message = "The migrate ceiling must have no SSM and no KMS statement."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "kms:") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "kms:")
    error_message = "KMS is allowed only when a dedicated key ARN is given (gateway here)."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway", "migrate"] : length(replace(aws_iam_policy.ecs_execution[k].policy, "/\\s/", "")) <= 6144])
    error_message = "Each ceiling must fit the managed policy limit (6,144 non-whitespace characters)."
  }
}

# Service isolation: no secret or parameter of one service appears in another service's ceiling.
run "no_cross_service_secrets" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/enrollment-service-AbCdEf"]
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name = "ranikun/platform/gateway"
        log_group_name      = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names = ["/ranikun/dev/gateway/cloudflared"]
      }
      migrate = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/dev-carelog-migrate"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names = []
      }
    }
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "enrollment-service") && !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "redis-MnOpQr") && !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "/ranikun/dev/core/")
    error_message = "The gateway ceiling must not contain carelog or core names."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["core"].policy, "tunnel-token") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "/ranikun/dev/gateway/") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "enrollment-service")
    error_message = "The core ceiling must not contain gateway or carelog names."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "migrate-db") && !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "tunnel-token") && !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "/ranikun/dev/core/")
    error_message = "The carelog-api ceiling must not contain the migrate secret or other services' names."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["migrate"].policy, "enrollment") && !strcontains(aws_iam_policy.ecs_execution["migrate"].policy, "parameter/") && strcontains(aws_iam_policy.ecs_execution["migrate"].policy, "migrate-db-Ab12Cd")
    error_message = "The migrate ceiling must hold only its own migrate-db secret and no SSM name."
  }
}

# Variable and precondition rejections. Each run has one defect. expect_failures names the check that must fire.
run "reject_wildcard_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/*"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_wildcard_secret_arn" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/*"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_finance_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/finance/db-applied-sha"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_shared_db_admin_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/shared/shared-db-admin"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_other_service_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_dot_dot_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/../shared/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_migrate_db_secret_for_api" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_wrong_ecr_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_finance_key" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      finance = {
        ecr_repository_name = "ranikun/finance/api"
        log_group_name      = "/ecs/ranikun-finance-dev-api"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/finance/x"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_migrate_log_group_for_api" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/dev-carelog-migrate"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_kms_alias_arn" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
        kms_key_arn         = "arn:aws:kms:ap-northeast-2:123456789012:alias/aws/ssm"
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_migrate_with_ssm_names" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      migrate = {
        ecr_repository_name = "ranikun/carelog/api"
        log_group_name      = "/ecs/dev-carelog-migrate"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names = ["/ranikun/dev/carelog/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_secret_suffix_length" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQ"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

# Switch on with a service that has no SSM name: refused (precondition on the resource).
run "reject_service_without_ssm_names_when_on" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names = []
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

# Secret ARN from another account: refused (precondition, account is a plan-time input, not a validation).
run "reject_secret_from_other_account" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = ["arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

run "reject_kms_key_other_region" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
        kms_key_arn         = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

# Switch on but only some keys given: the output check refuses (a missing service would have no ceiling).
run "reject_missing_keys_when_on" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [output.ecs_execution_boundary_arns]
}

# Inputs given but switch off: still nothing created.
run "inputs_without_switch_create_nothing" {
  command = plan
  variables {
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name = "ranikun/platform/core"
        log_group_name      = "/ecs/ranikun-platform-dev-core"
        old_secret_arns     = []
        ssm_parameter_names = ["/ranikun/dev/core/claims"]
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 0 && output.ecs_execution_boundary_arns["core"] == null
    error_message = "Inputs alone (switch off) must not create any ceiling."
  }
}
