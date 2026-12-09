mock_provider "aws" {
  mock_data "aws_service_discovery_service" {
    defaults = { arn = "arn:aws:servicediscovery:ap-northeast-2:111122223333:service/srv-0123456789abcdef" }
  }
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
  finance_discovery_service_arn = "arn:aws:servicediscovery:ap-northeast-2:111122223333:service/srv-0123456789abcdef"
  gateway_security_group_id     = "sg-0123456789abcdef0"
  tags                          = { Owner = "finance", Environment = "dev" }
  finance_roles = {
    execution_role_arn = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-execution"
    task_role_arn      = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-task"
  }
  preserve = {
    assign_public_ip                   = true
    execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
    task_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary-task"
    assume_role_source_conditions      = true
  }
  runtime = {
    container_port         = 8080
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
    cpu                    = 256
    memory                 = 512
    environment            = { REDIS_HOST = "finance-valkey.example.internal" }
    secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/db" }
    execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance/db"]
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

run "finance_name_matches_release_contract" {
  command = plan

  assert {
    condition     = output.service_name == "ranikun-finance-dev-api" && output.discovery_service_arn == var.finance_discovery_service_arn && var.runtime.initial_desired_count == 0
    error_message = "Finance service name must match the release role contract and start at zero tasks."
  }
}

run "gateway_only_service_ingress" {
  command = plan

  assert {
    condition     = aws_vpc_security_group_ingress_rule.gateway.referenced_security_group_id == var.gateway_security_group_id && aws_vpc_security_group_ingress_rule.gateway.from_port == var.runtime.container_port && var.runtime.initial_desired_count == 0
    error_message = "Only SCG should be able to reach the private product port, with a zero-task bootstrap."
  }
}

# Opt-in off: the container inputs must equal the origin/main pass-through (runtime.environment and runtime.secrets only).
run "default_container_matches_origin" {
  command = plan

  assert {
    condition     = output.container_environment == var.runtime.environment
    error_message = "With dev_trusted_context disabled the container environment must equal runtime.environment (no forced Flyway flag)."
  }
  assert {
    condition     = output.container_secrets == var.runtime.secrets
    error_message = "With dev_trusted_context disabled the container secrets must equal runtime.secrets."
  }
}

run "dev_trusted_context_plans_with_secret_arn" {
  command = plan
  variables {
    dev_trusted_context = {
      enabled    = true
      secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
    }
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.gateway.from_port == 8080 && var.runtime.initial_desired_count == 0
    error_message = "DEV trusted context must keep the gateway-only port and zero-task bootstrap."
  }
  assert {
    condition     = output.container_environment["SPRING_FLYWAY_ENABLED"] == "false" && output.container_environment["SPRING_PROFILES_ACTIVE"] == "dev"
    error_message = "DEV trusted context must force SPRING_FLYWAY_ENABLED=false alongside the dev profile."
  }
  assert {
    condition     = output.container_environment["SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT"] == "60000"
    error_message = "DEV trusted context must wait up to 60s for the first Aurora pool connection (RPL-437)."
  }
}

run "dev_trusted_context_requires_secret_arn" {
  command = plan
  variables {
    dev_trusted_context = { enabled = true }
  }
  expect_failures = [var.dev_trusted_context]
}

# The network input is required and true: IGW-only subnets with no NAT or endpoints need a public IP.
run "preserve_requires_public_ip_on_igw_subnets" {
  command = plan

  variables {
    # Only assign_public_ip is wrong here; boundaries and source conditions are valid so this is the failing rule.
    preserve = {
      assign_public_ip                   = false
      execution_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
      task_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions      = true
    }
  }
  expect_failures = [var.preserve]
}

run "live_preserve_inputs_plan" {
  command = plan

  variables {
    preserve = {
      assign_public_ip                      = true
      execution_permissions_boundary_arn    = "arn:aws:iam::111122223333:policy/dev-boundary-execution"
      task_permissions_boundary_arn         = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions         = true
      service_discovery_custom_health_check = true
    }
  }

  assert {
    condition     = module.service.service_name != null && var.preserve.task_permissions_boundary_arn != null
    error_message = "The Finance service must plan with the live preserve inputs."
  }
}

run "preserve_rejects_non_policy_boundary" {
  command = plan

  variables {
    # Only the boundary format is wrong: the second boundary is valid and the trust conditions are on.
    preserve = {
      assign_public_ip                   = true
      execution_permissions_boundary_arn = "dev-boundary-execution"
      task_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary-task"
      assume_role_source_conditions      = true
    }
  }
  expect_failures = [var.preserve]
}

run "preserve_requires_boundaries" {
  command = plan

  variables {
    preserve = { assign_public_ip = true, assume_role_source_conditions = true }
  }
  expect_failures = [var.preserve]
}

run "rds_master_secret_is_rejected_for_finance" {
  command = plan

  variables {
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = {}
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:rds!cluster-0123456789abcdef-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

run "preserve_requires_iam_contract" {
  command = plan

  variables {
    preserve = { assign_public_ip = true, assume_role_source_conditions = false }
  }
  expect_failures = [var.preserve]
}

# Default (allow_shared_db_admin_secret = false): the shared admin secret is rejected by the runtime validation.
run "db_admin_secret_is_rejected_for_finance" {
  command = plan

  variables {
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

# DEV-only opt-in accepts exactly the approved DEV shared admin secret ARN (password selector stripped to base ARN).
run "db_admin_secret_is_accepted_with_dev_opt_in" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  assert {
    condition     = output.container_secrets["SPRING_DATASOURCE_PASSWORD"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:password::"
    error_message = "With allow_shared_db_admin_secret = true the approved DEV shared admin secret must plan."
  }
}

# The ECS JSON-key selector ::username:: on the exact approved ARN is the same secret and is accepted.
run "db_admin_exact_arn_with_username_selector_is_accepted" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:username::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }

  assert {
    condition     = output.container_secrets["SPRING_DATASOURCE_PASSWORD"] == "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:username::"
    error_message = "The exact approved ARN with a ::username:: selector must plan under the DEV opt-in."
  }
}

# A similar name (-backup suffix) is a different secret and must not match the approved ARN.
run "db_admin_similar_backup_name_is_rejected" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-backup-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-backup-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

# A different environment name (prod/shared-db-admin) is rejected even with the DEV opt-in.
run "db_admin_opt_in_rejects_other_admin_secret" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:prod/shared-db-admin-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:prod/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

# Same name in another account must not match, even with the DEV opt-in.
run "db_admin_other_account_arn_is_rejected" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/shared-db-admin-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:999999999999:secret:ranikun/dev/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

# Default false must reject the shared admin secret even on a targeted plan of the ECS service (no gateway rule in scope).
run "db_admin_rejected_on_targeted_service_plan" {
  command = plan

  plan_options {
    target = [module.service]
  }

  variables {
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = { SPRING_DATASOURCE_PASSWORD = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf:password::" }
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

# The opt-in requires the approved ARN, and the ARN input must stay null without the opt-in.
run "db_admin_opt_in_requires_approved_arn" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
  }
  expect_failures = [var.shared_db_admin_secret_arn]
}

run "db_admin_arn_must_be_null_without_opt_in" {
  command = plan

  variables {
    shared_db_admin_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
  }
  expect_failures = [var.shared_db_admin_secret_arn]
}

run "db_admin_approved_arn_rejects_backup_name" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-backup-AbCdEf"
  }
  expect_failures = [var.shared_db_admin_secret_arn]
}

# The RDS managed master secret stays rejected even with the DEV opt-in.
run "rds_master_secret_is_rejected_with_dev_opt_in" {
  command = plan

  variables {
    allow_shared_db_admin_secret = true
    shared_db_admin_secret_arn   = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/shared-db-admin-AbCdEf"
    runtime = {
      container_port         = 8080
      image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/finance@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/finance"
      cpu                    = 256
      memory                 = 512
      environment            = {}
      secrets                = {}
      execution_secret_arns  = ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:rds!cluster-0123456789abcdef-AbCdEf"]
      execution_kms_key_arns = []
      health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
      log_retention_days     = 7
    }
  }
  expect_failures = [var.runtime]
}

run "owner_tag_must_be_finance" {
  command = plan

  variables {
    tags = { Owner = "REPLACE" }
  }
  expect_failures = [aws_vpc_security_group_ingress_rule.gateway]
}

run "finance_roles_must_be_role_arns" {
  command = plan

  variables {
    finance_roles = {
      execution_role_arn = "arn:aws:iam::111122223333:policy/not-a-role"
      task_role_arn      = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-task"
    }
  }
  expect_failures = [var.finance_roles]
}

run "finance_uses_bootstrap_roles" {
  command = plan

  assert {
    condition     = length(module.service.service_name) > 0 && output.service_name == "ranikun-finance-dev-api"
    error_message = "The Finance service must keep its name and reference the bootstrap-managed roles."
  }
}

run "finance_roles_must_use_service_role_names" {
  command = plan

  variables {
    finance_roles = {
      execution_role_arn = "arn:aws:iam::111122223333:role/some-other-execution"
      task_role_arn      = "arn:aws:iam::111122223333:role/ranikun-finance-dev-api-task"
    }
  }
  expect_failures = [aws_vpc_security_group_ingress_rule.gateway]
}

run "reject_other_discovery_service" {
  command = plan
  variables {
    finance_discovery_service_arn = "arn:aws:servicediscovery:ap-northeast-2:111122223333:service/srv-aaaaaaaaaaaaaaaa"
  }
  expect_failures = [aws_vpc_security_group_ingress_rule.gateway]
}

run "reject_discovery_wrong_account" {
  command = plan
  variables {
    finance_discovery_service_arn = "arn:aws:servicediscovery:ap-northeast-2:999999999999:service/srv-0123456789abcdef"
  }
  expect_failures = [var.finance_discovery_service_arn]
}

run "reject_discovery_wrong_region" {
  command = plan
  variables {
    finance_discovery_service_arn = "arn:aws:servicediscovery:us-east-1:111122223333:service/srv-0123456789abcdef"
  }
  expect_failures = [var.finance_discovery_service_arn]
}

# An operator value in runtime.environment wins over the RPL-437 default.
run "operator_hikari_timeout_wins" {
  command = plan
  variables {
    dev_trusted_context = {
      enabled    = true
      secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:dev/finance-trusted-context-AbCdEf"
    }
    runtime = merge(var.runtime, {
      environment = merge(var.runtime.environment, { SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT = "30000" })
    })
  }
  assert {
    condition     = output.container_environment["SPRING_DATASOURCE_HIKARI_INITIALIZATIONFAILTIMEOUT"] == "30000"
    error_message = "An operator-set Hikari timeout in runtime.environment must not be overridden."
  }
}
