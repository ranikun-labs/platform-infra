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

# Full fixture, switch on. Each document is compared character for character with the expected one.
run "on_three_exact_policies" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/server-bundle-AbCdEf"]
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
        ssm_kms_key_arn                 = "arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"
        secretsmanager_kms_key_arns     = ["arn:aws:kms:ap-northeast-2:123456789012:key/66666666-7777-8888-9999-000000000000"]
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 3 && alltrue([for k in ["carelog", "core", "gateway"] : aws_iam_policy.ecs_execution[k].path == "/dev-boundary/"])
    error_message = "Exactly three ceilings, each under /dev-boundary/."
  }

  assert {
    condition     = aws_iam_policy.ecs_execution["carelog"].name == "ranikun-carelog-dev-api-execution-ssm" && aws_iam_policy.ecs_execution["core"].name == "ranikun-platform-dev-core-execution-ssm" && aws_iam_policy.ecs_execution["gateway"].name == "ranikun-platform-dev-gateway-execution-ssm"
    error_message = "Ceiling names must match the expected service names."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["carelog"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepositories", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = [
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/api",
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/tls-proxy",
        ] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-carelog-dev-api:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/server-bundle-AbCdEf"] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/shared/enrollment-service"] },
        { Sid = "DecryptSsmParameterKey", Effect = "Allow", Action = ["kms:Decrypt"], Resource = ["arn:aws:kms:ap-northeast-2:123456789012:key/*"], Condition = { StringEquals = {
          "kms:EncryptionContext:PARAMETER_ARN" = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/shared/enrollment-service"],
          "kms:ViaService"                      = "ssm.ap-northeast-2.amazonaws.com",
        } } },
      ]
    })
    error_message = "carelog ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["core"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepositories", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = [
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/core",
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/trust-init",
        ] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-platform-dev-core:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/core/claims"] },
        { Sid = "DecryptSsmParameterKey", Effect = "Allow", Action = ["kms:Decrypt"], Resource = ["arn:aws:kms:ap-northeast-2:123456789012:key/*"], Condition = { StringEquals = {
          "kms:EncryptionContext:PARAMETER_ARN" = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/core/claims"],
          "kms:ViaService"                      = "ssm.ap-northeast-2.amazonaws.com",
        } } },
      ]
    })
    error_message = "core ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition = aws_iam_policy.ecs_execution["gateway"].policy == jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Sid = "EcrAuthToken", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
        { Sid = "EcrPullOwnRepositories", Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], Resource = [
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/cloudflared",
          "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/gateway",
        ] },
        { Sid = "OwnLogStreamsWrite", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/ranikun-platform-dev-gateway:*"] },
        { Sid = "DenyIamAndSts", Effect = "Deny", Action = ["iam:*", "sts:*"], Resource = ["*"] },
        { Sid = "RuntimeSecretsExact", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"] },
        { Sid = "ReadOwnSsmParametersExact", Effect = "Allow", Action = ["ssm:GetParameters"], Resource = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/gateway/cloudflared"] },
        { Sid = "DecryptSsmParameterKey", Effect = "Allow", Action = ["kms:Decrypt"], Resource = ["arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"], Condition = { StringEquals = {
          "kms:EncryptionContext:PARAMETER_ARN" = ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/gateway/cloudflared"],
          "kms:ViaService"                      = "ssm.ap-northeast-2.amazonaws.com",
        } } },
        { Sid = "DecryptSecretsManagerCustomerKeys", Effect = "Allow", Action = ["kms:Decrypt"], Resource = ["arn:aws:kms:ap-northeast-2:123456789012:key/66666666-7777-8888-9999-000000000000"], Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.ap-northeast-2.amazonaws.com" } } },
      ]
    })
    error_message = "gateway ceiling document differs from the expected document (exact comparison)."
  }

  assert {
    condition     = length(output.ecs_execution_boundary_arns) == 3
    error_message = "The output must list exactly the three services."
  }
}

# Module coverage: every repository, action and resource family that the module's execution policy grants is inside the
# ceiling. Module reference: modules/ecs-service/main.tf (ECR pull on app + additional repos, logs, secrets + ssm, kms).
run "ceiling_covers_module_grants" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/server-bundle-AbCdEf"]
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
        secretsmanager_kms_key_arns     = ["arn:aws:kms:ap-northeast-2:123456789012:key/66666666-7777-8888-9999-000000000000"]
      }
    }
  }

  # Repository set: the module's pull grant is app + additional repositories, nothing more.
  assert {
    condition = alltrue([
      toset(flatten([for s in jsondecode(aws_iam_policy.ecs_execution["gateway"].policy).Statement : s.Resource if s.Sid == "EcrPullOwnRepositories"])) == toset(["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/gateway", "arn:aws:ecr:ap-northeast-2:123456789012:repository/cloudflared"]),
      toset(flatten([for s in jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement : s.Resource if s.Sid == "EcrPullOwnRepositories"])) == toset(["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/core", "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/trust-init"]),
      toset(flatten([for s in jsondecode(aws_iam_policy.ecs_execution["carelog"].policy).Statement : s.Resource if s.Sid == "EcrPullOwnRepositories"])) == toset(["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/api", "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/tls-proxy"]),
    ])
    error_message = "Each service's ECR pull grant must cover exactly its app repository and its module-required additional repositories."
  }

  # Action set: the module grants these pull, log, secret, parameter and key actions; each ceiling must allow them.
  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : alltrue([for a in ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue", "ssm:GetParameters", "kms:Decrypt"] : anytrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : s.Effect == "Allow" && contains(s.Action, a)])])])
    error_message = "A module-granted action is missing from a ceiling."
  }

  # The gateway's required Secrets Manager customer key is reachable only through the Secrets Manager endpoint.
  assert {
    condition     = anytrue([for s in jsondecode(aws_iam_policy.ecs_execution["gateway"].policy).Statement : s.Sid == "DecryptSecretsManagerCustomerKeys" && try(s.Condition.StringEquals["kms:ViaService"], "") == "secretsmanager.ap-northeast-2.amazonaws.com"])
    error_message = "Secrets Manager customer keys must be limited to the Secrets Manager endpoint."
  }

  # The SSM default-key decrypt is limited to these exact parameters (encryption context), not to every parameter.
  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement : s.Sid != "DecryptSsmParameterKey" || (try(s.Condition.StringEquals["kms:EncryptionContext:PARAMETER_ARN"], []) == ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/core/claims"] && try(s.Condition.StringEquals["kms:ViaService"], "") == "ssm.ap-northeast-2.amazonaws.com")])
    error_message = "The SSM key decrypt must be bound to the service's exact parameter ARNs and to the SSM endpoint."
  }
}

# Shape rules for all three ceilings.
run "shape_rules_all_three" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/server-bundle-AbCdEf"]
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
        ssm_kms_key_arn                 = "arn:aws:kms:ap-northeast-2:123456789012:key/11111111-2222-3333-4444-555555555555"
      }
    }
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : alltrue([for a in s.Action : !contains(["ssm:GetParameter", "ssm:GetParametersByPath", "ssm:GetParameterHistory", "ssm:PutParameter"], a)])])])
    error_message = "No ceiling may contain GetParameter, GetParametersByPath, GetParameterHistory or PutParameter."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : s.Resource == ["*"] ? contains(["EcrAuthToken", "DenyIamAndSts"], s.Sid) : true])])
    error_message = "Resource \"*\" is allowed only for ecr:GetAuthorizationToken and the iam/sts Deny."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : alltrue([for r in s.Resource : r == "*" || !strcontains(r, "*") || endswith(r, ":*") || (s.Sid == "DecryptSsmParameterKey" && endswith(r, "key/*"))])])])
    error_message = "A wildcard may appear only as \"*\", the log-stream suffix \":*\", or key/* in the SSM decrypt statement (which is bound by encryption context)."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : alltrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : (!contains(s.Action, "ssm:GetParameters") || alltrue([for r in s.Resource : startswith(r, "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/")]))])])
    error_message = "ssm:GetParameters must name only exact parameters under ranikun/dev/."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : anytrue([for s in jsondecode(aws_iam_policy.ecs_execution[k].policy).Statement : s.Sid == "DenyIamAndSts" && s.Effect == "Deny" && contains(s.Action, "iam:*") && contains(s.Action, "sts:*")])])
    error_message = "Every ceiling must carry the explicit Deny for iam:* and sts:*."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement : s.Sid == "DecryptSecretsManagerCustomerKeys"])
    error_message = "Secrets Manager key decrypt appears only when a customer key is given."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : length(replace(aws_iam_policy.ecs_execution[k].policy, "/\\s/", "")) <= 6144])
    error_message = "Each ceiling must fit the managed policy limit (6,144 non-whitespace characters)."
  }
}

# Service isolation and the migrate-db secret: no name of one service appears in another service's ceiling.
run "no_cross_service_names" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/server-bundle-AbCdEf"]
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/cloudflare/tunnel-token-YzAbCd"]
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "server-bundle") && !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "redis-MnOpQr") && !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "parameter/ranikun/dev/core/") && !strcontains(aws_iam_policy.ecs_execution["gateway"].policy, "trust-init")
    error_message = "The gateway ceiling must not contain carelog or core names."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["core"].policy, "tunnel-token") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "parameter/ranikun/dev/gateway/") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "tls-proxy") && !strcontains(aws_iam_policy.ecs_execution["core"].policy, "cloudflared")
    error_message = "The core ceiling must not contain gateway or carelog names."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "tunnel-token") && !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "parameter/ranikun/dev/core/") && !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "cloudflared") && !strcontains(aws_iam_policy.ecs_execution["carelog"].policy, "trust-init")
    error_message = "The carelog ceiling must not contain other services' names."
  }

  assert {
    condition     = alltrue([for k in ["carelog", "core", "gateway"] : !strcontains(aws_iam_policy.ecs_execution[k].policy, "migrate-db")])
    error_message = "No service ceiling may contain the migrate-db secret."
  }
}

# Variable and precondition rejections. Each run has one defect; expect_failures names the check that must fire.
run "reject_wildcard_ssm_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/*"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/*"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/finance/db-applied-sha"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/shared-db-admin"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/carelog/enrollment-service"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/../shared/claims"]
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
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-Ab12Cd"]
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_wrong_app_ecr_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_gateway_empty_additional_repositories" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = []
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

# core and carelog may run without a sidecar or init image: an empty list is accepted for them.
run "accept_empty_additional_for_core_and_carelog" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = []
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = []
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 3 && length(jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement[1].Resource) == 1 && length(jsondecode(aws_iam_policy.ecs_execution["carelog"].policy).Statement[1].Resource) == 1
    error_message = "core and carelog must accept an empty additional list and keep only their app repository."
  }
}

# The gateway sidecar image may have another name than cloudflared: any plain repository name in the list is accepted.
run "accept_gateway_sidecar_with_other_name" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = []
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = []
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["gateway-tunnel"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }

  assert {
    condition     = contains(jsondecode(aws_iam_policy.ecs_execution["gateway"].policy).Statement[1].Resource, "arn:aws:ecr:ap-northeast-2:123456789012:repository/gateway-tunnel")
    error_message = "A gateway sidecar repository with a name other than cloudflared must be allowed when listed."
  }
}

run "reject_wildcard_additional_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/*"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_finance_additional_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/finance/api"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_other_service_app_as_additional" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared", "ranikun/platform/core"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_additional_repository_as_arn" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_core_log_group_not_pinned" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_gateway_log_group_not_pinned" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway-old"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_carelog_log_group_with_migrate" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/dev-carelog-migrate"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_migrate_key" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      migrate = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/dev-carelog-migrate"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
        ssm_kms_key_arn                 = "arn:aws:kms:ap-northeast-2:123456789012:alias/aws/ssm"
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_secretsmanager_kms_wildcard" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
        secretsmanager_kms_key_arns     = ["arn:aws:kms:ap-northeast-2:123456789012:key/*"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/shared-identity/redis-MnOpQ"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

# Precondition rejections (account and region are plan-time inputs, checked on the resource).
run "reject_secret_from_other_account" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = ["arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/shared-identity/redis-MnOpQr"]
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

run "reject_ssm_kms_key_other_region" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
        ssm_kms_key_arn                 = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

run "reject_secretsmanager_kms_other_account" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
        secretsmanager_kms_key_arns     = ["arn:aws:kms:ap-northeast-2:999999999999:key/66666666-7777-8888-9999-000000000000"]
      }
    }
  }
  expect_failures = [aws_iam_policy.ecs_execution]
}

# Switch on with only some keys: the output check refuses (a missing service would have no ceiling).
run "reject_missing_keys_when_on" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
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
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.ecs_execution) == 0 && output.ecs_execution_boundary_arns["core"] == null
    error_message = "Inputs alone (switch off) must not create any ceiling."
  }
}

# RPL-636 sidecar on the service's own app repository (gateway cloudflared shares ranikun/platform/gateway).
# The own app repository is accepted as an additional name, listed once in the pull statement.
run "accept_gateway_sidecar_on_own_app_repository_once" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/core-trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["ranikun/platform/gateway"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.ecs_execution["gateway"].policy).Statement : s if s.Sid == "EcrPullOwnRepositories"][0].Resource) == 1
    error_message = "The app repository listed again as sidecar must appear exactly once in the pull statement."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.ecs_execution["gateway"].policy).Statement : s if s.Sid == "EcrPullOwnRepositories"][0].Resource[0] == "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/gateway"
    error_message = "The single pull resource must be the gateway app repository ARN."
  }
}

# Own app repository listed as additional is allowed for carelog and core (the same rule as gateway), listed once.
# core lists its own repository together with the trust-init repository; the pull list keeps two ARNs.
run "accept_own_repository_as_additional_once_for_carelog_and_core" {
  command = plan

  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/carelog/api", "ranikun/carelog/tls-proxy"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/core", "ranikun/platform/core-trust-init"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["ranikun/platform/gateway"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.ecs_execution["carelog"].policy).Statement : s if s.Sid == "EcrPullOwnRepositories"][0].Resource) == 2
    error_message = "carelog: app repository listed as additional must not duplicate; app + tls-proxy expected (2)."
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement : s if s.Sid == "EcrPullOwnRepositories"][0].Resource) == 2
    error_message = "core: own app repository listed as additional must not duplicate; app + trust-init expected (2)."
  }

  assert {
    condition     = contains([for s in jsondecode(aws_iam_policy.ecs_execution["core"].policy).Statement : s if s.Sid == "EcrPullOwnRepositories"][0].Resource, "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/platform/core")
    error_message = "core: its own app repository ARN must be in the pull statement."
  }
}

# Another service's app repository stays refused, for gateway, core and carelog alike.
run "reject_gateway_with_carelog_app_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      gateway = {
        ecr_repository_name             = "ranikun/platform/gateway"
        additional_ecr_repository_names = ["cloudflared", "ranikun/carelog/api"]
        log_group_name                  = "/ecs/ranikun-platform-dev-gateway"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/gateway/cloudflared"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_core_with_gateway_app_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      core = {
        ecr_repository_name             = "ranikun/platform/core"
        additional_ecr_repository_names = ["ranikun/platform/gateway"]
        log_group_name                  = "/ecs/ranikun-platform-dev-core"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/core/claims"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}

run "reject_carelog_with_core_app_repository" {
  command = plan
  variables {
    ecs_execution_boundary_enabled = true
    ecs_execution_boundary_inputs = {
      carelog = {
        ecr_repository_name             = "ranikun/carelog/api"
        additional_ecr_repository_names = ["ranikun/platform/core"]
        log_group_name                  = "/ecs/ranikun-carelog-dev-api"
        old_secret_arns                 = []
        ssm_parameter_names             = ["/ranikun/dev/shared/enrollment-service"]
      }
    }
  }
  expect_failures = [var.ecs_execution_boundary_inputs]
}
