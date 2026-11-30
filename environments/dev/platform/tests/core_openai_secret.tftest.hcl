mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  aws_region             = "ap-northeast-2"
  aws_account_id         = "111122223333"
  name_prefix            = "test-dev"
  vpc_id                 = "vpc-0123456789abcdef0"
  private_subnet_ids     = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids      = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn            = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id           = "ns-0123456789abcdef0"
  namespace_name         = "dev.internal"
  certificate_arn        = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs      = ["192.0.2.0/24"]
  gateway_readiness_path = "/actuator/health/readiness"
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

# Default off: no secret entry, no inline policy, and the Core container inputs keep the origin shape.
run "default_off_is_no_diff" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.core_openai_secret_read) == 0
    error_message = "Default core_openai_secret must not create an execution-role policy."
  }
  assert {
    condition     = jsonencode(output.core_container_secrets) == jsonencode({}) && !contains(keys(output.core_container_secrets), "OPENAI_API_KEY")
    error_message = "Default core_openai_secret must not add any Core secrets[] entry."
  }
  assert {
    condition     = jsonencode(output.core_container_environment) == jsonencode({ PLATFORM_CORE_PORT = "8081" })
    error_message = "Default core_openai_secret must not change the Core environment."
  }
}

# Enabled: exactly one secrets[] entry (Core only), exactly one policy statement, no KMS statement without a CMK.
run "enabled_adds_one_secret_and_one_statement" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    }
  }

  assert {
    condition     = length(output.core_container_secrets) == 1 && output.core_container_secrets["OPENAI_API_KEY"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    error_message = "Enabled core_openai_secret must add exactly one secrets[] entry with the exact ARN."
  }
  assert {
    condition     = length(output.gateway_container_secrets) == 0 && length(output.gateway_container_environment) == 3
    error_message = "The OpenAI key must not reach the Gateway container."
  }
  assert {
    condition     = length(aws_iam_role_policy.core_openai_secret_read) == 1
    error_message = "Enabled core_openai_secret must add exactly one execution-role policy."
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement) == 1 && length(jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement[0].Action) == 1 && contains(jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement[0].Action, "secretsmanager:GetSecretValue") && jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement[0].Resource == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    error_message = "The policy must be one GetSecretValue statement on the exact secret ARN."
  }
}

# json_key appends the ECS JSON selector to valueFrom; the IAM resource stays the bare secret ARN.
run "json_key_selector_keeps_iam_resource_exact" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
      json_key                     = "api_key"
    }
  }

  assert {
    condition     = output.core_container_secrets["OPENAI_API_KEY"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf:api_key::"
    error_message = "json_key must be appended as :<key>:: to valueFrom."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement[0].Resource == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    error_message = "IAM resource must stay the bare secret ARN when json_key is set."
  }
}

# Customer-managed key: one extra statement, restricted to Secrets Manager calls for this secret.
run "cmk_adds_scoped_decrypt_statement" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
      kms_key_arn                  = "arn:aws:kms:ap-northeast-2:111122223333:key/11111111-2222-3333-4444-555555555555"
    }
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement) == 2
    error_message = "A customer-managed key must add exactly one KMS statement."
  }
  assert {
    condition = jsondecode(aws_iam_role_policy.core_openai_secret_read[0].policy).Statement[1].Condition.StringEquals == {
      "kms:ViaService"                  = "secretsmanager.ap-northeast-2.amazonaws.com"
      "kms:EncryptionContext:SecretARN" = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    }
    error_message = "KMS decrypt must be limited by kms:ViaService and the SecretARN encryption context."
  }
}

run "rejects_enabled_without_secret" {
  command = plan
  variables {
    core_openai_secret = { enabled = true, boundary_permission_verified = true }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_shared_or_admin_secret_name" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_other_service_secret_name" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-ai/openai-AbCdEf"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_wrong_account" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/core/openai-AbCdEf"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_wrong_region" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:us-east-1:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_version_suffix_or_wildcard_arn" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-??????"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_missing_random_suffix" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_bad_json_key" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
      json_key                     = "api key:bad"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_kms_alias_arn" {
  command = plan
  variables {
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
      kms_key_arn                  = "arn:aws:kms:ap-northeast-2:111122223333:alias/aws/secretsmanager"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_kms_when_disabled" {
  command = plan
  variables {
    core_openai_secret = {
      kms_key_arn = "arn:aws:kms:ap-northeast-2:111122223333:key/11111111-2222-3333-4444-555555555555"
    }
  }
  expect_failures = [var.core_openai_secret]
}

run "rejects_plaintext_openai_env_on_core" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, {
      environment = { OPENAI_API_KEY = "x" }
    })
  }
  expect_failures = [var.core_runtime]
}

run "rejects_plaintext_openai_env_on_gateway" {
  command = plan
  variables {
    gateway_runtime = merge(var.gateway_runtime, {
      environment = { OPENAI_API_KEY = "x" }
    })
  }
  expect_failures = [var.gateway_runtime]
}

run "rejects_openai_secret_on_gateway" {
  command = plan
  variables {
    gateway_runtime = merge(var.gateway_runtime, {
      secrets = { OPENAI_API_KEY = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf" }
    })
  }
  expect_failures = [var.gateway_runtime]
}

run "rejects_duplicate_openai_key_in_core_secrets" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, {
      secrets = { OPENAI_API_KEY = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf" }
    })
    core_openai_secret = {
      enabled                      = true
      boundary_permission_verified = true
      secret_arn                   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    }
  }
  expect_failures = [var.core_runtime]
}

# Regression cases are review candidates; hosted CI must run them at the exact head.
run "rejects_enabled_without_boundary_attestation" {
  command = plan
  variables {
    core_openai_secret = {
      enabled    = true
      secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf"
    }
  }
  expect_failures = [var.core_openai_secret]
}
run "rejects_core_relaxed_property_alias" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, { environment = { PLATFORM_SHARED_AI_OPENAI_API_KEY = "test-only" } })
  }
  expect_failures = [var.core_runtime]
}
run "rejects_disabled_core_secret_bypass" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, { secrets = { ALIAS = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf" } })
  }
  expect_failures = [var.core_runtime]
}
run "rejects_gateway_dedicated_secret_alias" {
  command = plan
  variables {
    gateway_runtime = merge(var.gateway_runtime, { secrets = { ALIAS = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf" } })
  }
  expect_failures = [var.gateway_runtime]
}
run "rejects_spring_application_json_key" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, { environment = { SPRING_APPLICATION_JSON = "{\"platform\":{\"shared-ai\":{\"openai\":{\"api-key\":\"test-only\"}}}}" } })
  }
  expect_failures = [var.core_runtime]
}
run "rejects_gateway_sidecar_key_alias" {
  command = plan
  variables {
    gateway_additional_containers = [{ name = "sidecar", image = "test@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", environment = [{ name = "PLATFORM_SHARED_AI_OPENAI_API_KEY", value = "test-only" }] }]
  }
  expect_failures = [var.gateway_additional_containers]
}

run "rejects_gateway_sidecar_dedicated_secret_alias" {
  command = plan
  variables {
    gateway_additional_containers = [{ name = "sidecar", image = "test@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", secrets = [{ name = "OTHER", valueFrom = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/core/openai-AbCdEf" }] }]
  }
  expect_failures = [var.gateway_additional_containers]
}

run "rejects_jvm_openai_override" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, { environment = { JAVA_TOOL_OPTIONS = "-Dplatform.shared-ai.openai.api-key=test-only" } })
  }
  expect_failures = [var.core_runtime]
}

run "permits_noncredential_openai_model_and_timeout" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, {
      environment = {
        SPRING_APPLICATION_JSON = "{\"platform\":{\"shared-ai\":{\"openai\":{\"model\":\"test-model\"}}}}"
        JAVA_TOOL_OPTIONS       = "-Dplatform.shared-ai.openai.timeout=30s"
      }
    })
  }
  assert {
    condition     = length(aws_iam_role_policy.core_openai_secret_read) == 0 && !contains(keys(output.core_container_secrets), "OPENAI_API_KEY")
    error_message = "Non-credential model and timeout settings do not enable secret injection."
  }
}

run "rejects_nested_json_after_sibling_object" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, {
      environment = { SPRING_APPLICATION_JSON = "{\"platform\":{\"shared-ai\":{\"openai\":{\"aaa\":{\"x\":1},\"api-key\":\"test-only\"}}}}" }
    })
  }
  expect_failures = [var.core_runtime]
}

run "rejects_json_escaped_key" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, {
      environment = { SPRING_APPLICATION_JSON = "{\"platform\":{\"shared-ai\":{\"op\\u0065nai\":{\"api-key\":\"test-only\"}}}}" }
    })
  }
  expect_failures = [var.core_runtime]
}

run "rejects_malformed_spring_application_json" {
  command = plan
  variables {
    core_runtime = merge(var.core_runtime, { environment = { SPRING_APPLICATION_JSON = "{" } })
  }
  expect_failures = [var.core_runtime]
}
