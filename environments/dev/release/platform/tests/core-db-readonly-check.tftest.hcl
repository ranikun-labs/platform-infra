mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  permissions_boundaries = {
    gateway = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy" }
    core    = { publish = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish", deploy = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy" }
  }
  # Test-only expected pattern; these are not observed minted application claims.
  github_oidc_subjects = {
    gateway = { publish = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-gateway-publish", deploy = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-gateway-deploy" }
    core    = { publish = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-core-publish", deploy = "repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-core-deploy" }
  }
  aws_account_id           = "123456789012"
  aws_region               = "us-east-1"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  cluster_name             = "dev-shared"
  name_prefix              = "ranikun-platform-dev"
}

# Default (disabled): no resources.
run "disabled_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 0 && length(aws_iam_role.core_db_check_execution) == 0 && length(aws_cloudwatch_log_group.core_db_check) == 0 && length(aws_iam_role_policy.core_db_check_execution) == 0
    error_message = "With core_db_readonly_check_enabled=false the check must create zero resources."
  }
  assert {
    condition     = length(aws_security_group.core_db_check) == 0 && length(aws_vpc_security_group_egress_rule.core_check_https) == 0
    error_message = "With the check disabled there must be no security group or egress rules."
  }
  assert {
    condition     = output.core_db_readonly_check_task_family == null && output.core_db_readonly_check_security_group_id == null
    error_message = "Outputs must be null while disabled."
  }
}

# Enabled: four task resources plus one dedicated security group; no task role; awsvpc; read-only SQL; verify-full.
run "enabled_plans_resources" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 1 && length(aws_iam_role.core_db_check_execution) == 1 && length(aws_cloudwatch_log_group.core_db_check) == 1 && length(aws_iam_role_policy.core_db_check_execution) == 1
    error_message = "Enabled check must plan exactly one log group, one execution role, one inline policy and one task definition."
  }
  assert {
    condition     = length(aws_security_group.core_db_check) == 1
    error_message = "Enabled check must plan exactly one dedicated security group."
  }
  assert {
    condition     = aws_ecs_task_definition.core_db_check[0].network_mode == "awsvpc" && aws_ecs_task_definition.core_db_check[0].family == "dev-core-db-readonly-check"
    error_message = "Task definition must be awsvpc with the dedicated family."
  }
  assert {
    condition     = aws_ecs_task_definition.core_db_check[0].task_role_arn == null
    error_message = "The check must have no task role (psql calls no AWS API)."
  }
  assert {
    condition     = can(regex("START TRANSACTION READ ONLY", aws_ecs_task_definition.core_db_check[0].container_definitions)) && can(regex("verify-full", aws_ecs_task_definition.core_db_check[0].container_definitions)) && can(regex("truststore.pki.rds.amazonaws.com/us-east-1/us-east-1-bundle.pem", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "Command must use a read-only session, verify-full and the regional RDS CA bundle."
  }
  assert {
    condition     = can(regex("postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "Image must be the digest-pinned postgres:16-alpine index."
  }
  assert {
    condition     = can(regex("\"valueFrom\":\"arn:aws:ssm:us-east-1:123456789012:parameter/dev/platform/core-db-check/password\"", aws_ecs_task_definition.core_db_check[0].container_definitions)) && !can(regex("secretsmanager|:password::|:username::", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "PGPASSWORD must come from the SSM parameter ARN (no JSON field ref, no Secrets Manager)."
  }
  assert {
    condition     = length([for x in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].secrets : x.name if x.name == "PGUSER"]) == 0 && length([for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "PGUSER" && e.value == "core_readonly"]) == 1
    error_message = "PGUSER is not secret: it must be a plain environment variable equal to expected_db_user."
  }
  assert {
    condition     = toset(data.aws_iam_policy_document.core_check_execution.statement[0].actions) == toset(["ssm:GetParameters"]) && toset(data.aws_iam_policy_document.core_check_execution.statement[0].resources) == toset(["arn:aws:ssm:us-east-1:123456789012:parameter/dev/platform/core-db-check/password"]) && toset(data.aws_iam_policy_document.core_check_execution.statement[1].actions) == toset(["kms:Decrypt"]) && length(data.aws_iam_policy_document.core_check_execution.statement[1].condition) == 1 && one(data.aws_iam_policy_document.core_check_execution.statement[1].condition).variable == "kms:ViaService" && toset(one(data.aws_iam_policy_document.core_check_execution.statement[1].condition).values) == toset(["ssm.us-east-1.amazonaws.com"]) && toset(data.aws_iam_policy_document.core_check_execution.statement[2].actions) == toset(["logs:CreateLogStream", "logs:PutLogEvents"])
    error_message = "Execution policy must allow ssm:GetParameters on the one parameter ARN, kms:Decrypt via ssm only, and no secretsmanager action."
  }
}

# Egress shape. No-inbound is checked statically (ingress is computed at plan, so tests cannot read it); see README.
run "security_group_has_no_inbound" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.core_check_https[0].from_port == 443 && aws_vpc_security_group_egress_rule.core_check_https[0].cidr_ipv4 == "0.0.0.0/0"
    error_message = "Egress must be HTTPS 443 only to IPv4 any."
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.core_check_db[0].referenced_security_group_id == "sg-0123456789abcdef0" && aws_vpc_security_group_egress_rule.core_check_db[0].from_port == 5432
    error_message = "DB egress must target only the DB security group on the DB port."
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.core_check_dns_udp[0].cidr_ipv4 == "10.0.0.0/16" && aws_vpc_security_group_egress_rule.core_check_dns_tcp[0].cidr_ipv4 == "10.0.0.0/16"
    error_message = "DNS egress must be limited to the VPC CIDR."
  }
}

run "enabled_boundary_is_input_only" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = merge({
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
      }, {
      execution_permissions_boundary_arn = "arn:aws:iam::123456789012:policy/dev-boundary/example-core-db-check-execution"
    })
  }
  assert {
    condition     = aws_iam_role.core_db_check_execution[0].permissions_boundary == "arn:aws:iam::123456789012:policy/dev-boundary/example-core-db-check-execution"
    error_message = "The execution role boundary must come from input, not be created here."
  }
}

run "boundary_default_is_null" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = aws_iam_role.core_db_check_execution[0].permissions_boundary == null
    error_message = "With no input, the execution role must have no permissions boundary (none is created)."
  }
}

run "enabled_without_subnets_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = merge({
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }, { subnet_ids = [] })
  }
  expect_failures = [aws_security_group.core_db_check, aws_ecs_task_definition.core_db_check]
}

run "enabled_without_parameter_name_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = merge({
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }, { db_password_parameter_name = "" })
  }
  expect_failures = [aws_security_group.core_db_check, aws_ecs_task_definition.core_db_check]
}

run "reject_tag_image" {
  command = plan
  variables {
    core_db_readonly_check = { image = "postgres:16-alpine" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_parameter_arn_as_name" {
  command = plan
  variables {
    core_db_readonly_check = { db_password_parameter_name = "arn:aws:ssm:us-east-1:123456789012:parameter/x" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_credentials_in_host" {
  command = plan
  variables {
    core_db_readonly_check = { db_host = "user:pass@core-db.internal.example" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_bad_subnet_id" {
  command = plan
  variables {
    core_db_readonly_check = { subnet_ids = ["subnet-x"] }
  }
  expect_failures = [var.core_db_readonly_check]
}

# Gate and read-only transaction: the SQL is checked as strings (mock provider cannot run psql). Live behavior is covered
# by tests/core-db-gate-repro.sh (real PostgreSQL 16), not by this file.
run "gate_and_read_only_transaction" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = can(regex("ON_ERROR_STOP=1 -c", jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].command[2])) && can(regex("SESSION_SQL", jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].command[2])) && !can(regex("GATE_SQL|CHECK_SQL", jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].command[2]))
    error_message = "The command must run one psql session with ON_ERROR_STOP=1 and the single SESSION_SQL."
  }

  assert {
    condition     = can(regex("START TRANSACTION READ ONLY", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("COMMIT;", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The session must run inside one explicit START TRANSACTION READ ONLY ... COMMIT block."
  }

  assert {
    condition     = can(regex("RAISE EXCEPTION", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must raise an exception on any violation."
  }

  assert {
    condition     = can(regex("current_user <> 'core_readonly'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must require the session user to equal the expected read-only user."
  }

  assert {
    condition     = can(regex("rolsuper", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("rolcreaterole", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("rolcreatedb", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("pg_auth_members", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("nspowner", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("relowner", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_table_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_any_column_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'INSERT'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'UPDATE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'DELETE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'TRUNCATE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_schema_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_database_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must cover superuser/CREATEROLE/CREATEDB, zero role memberships (pg_auth_members), direct schema/table ownership, table and column write privileges, and CREATE."
  }

  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.name if e.name == "PGPASSWORD"]) == 0
    error_message = "The password must not be a plain environment variable; it must come from ECS secrets only."
  }

  assert {
    condition     = length([for x in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].secrets : x.name if x.name == "PGPASSWORD"]) == 1
    error_message = "PGPASSWORD must be injected from SSM (secrets)."
  }
}

run "enabled_without_expected_user_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
    }
  }
  expect_failures = [aws_security_group.core_db_check, aws_ecs_task_definition.core_db_check]
}

run "reject_bad_expected_user" {
  command = plan
  variables {
    core_db_readonly_check = { expected_db_user = "Bad-User;DROP" }
  }
  expect_failures = [var.core_db_readonly_check]
}

# Report (RPL-548): status groups, V4-V6 presence, open transactions. Catalog reads only; no new grant; no HCL-unsafe characters.
run "readonly_report_queries" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check_scope   = "wide"
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = can(regex("pg_stat_activity", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("unreadable_sessions", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("open_over_60s", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The report must count open transactions from pg_stat_activity, including the unreadable (masked) sessions and the over-60-seconds count."
  }
  assert {
    condition     = can(regex("platform_accounts_status_check", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("WITHDRAWN", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("기타", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The status report must check the V4 CHECK name and WITHDRAWN, and group anything outside the allowed values as 기타."
  }
  assert {
    condition     = can(regex("shared_signup", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("dev_ai_access", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("platform_accounts_version_column", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The report must print presence (있음/없음) for shared_signup, dev_ai_access and version without reading them."
  }
  assert {
    condition     = can(regex("lock_timeout = '3s'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("statement_timeout = '30s'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("START TRANSACTION READ ONLY", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The lock and statement timeouts and the READ ONLY transaction must stay in the session."
  }
  assert {
    condition     = !can(regex("FROM identity[.]shared_signup|FROM shared_signup", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && !can(regex("pg_monitor|pg_read_all_stats|pg_signal_backend|GRANT", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The report must not read shared_signup and must not need or grant any role (no pg_monitor, no pg_read_all_stats)."
  }
  assert {
    condition     = !can(regex("[\"\\\\]", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The session SQL is embedded in an HCL double-quoted string: it must not contain a double quote or a backslash."
  }
  assert {
    condition     = can(regex("datname = current_database[(][)]", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("visible_oldest_open_seconds", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("확인 불가", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "Session counts must be limited to the current database, and an unreadable other-role session must print 확인 불가 instead of 없음 or 0."
  }
  assert {
    condition     = can(regex("FROM pg_locks l", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("l[.]locktype = 'relation'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("l[.]locktype = 'virtualxid'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("virtualxid_held_cluster_wide_excl_self", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The report must read pg_locks: relation locks on platform_accounts (held and waiting) and the cluster-wide virtualxid count."
  }
  assert {
    condition     = !can(regex("SELECT [a-z.]*pid|usename AS|client_addr|query AS|application_name", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The report must not print pid, user names, client addresses or query text."
  }
}

# Scope (RPL-548): the default is narrow. Owner approved only the Flyway history and the account status counts.
# The privilege gate is kept in both scopes (it is a safety check, not a report query).
run "scope_default_is_narrow" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
  }
  assert {
    condition     = var.core_db_readonly_check_scope == "narrow"
    error_message = "The default scope must be narrow."
  }
  assert {
    condition     = can(regex("FROM identity[.]flyway_schema_history", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("GROUP BY s[.]ord", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The narrow scope must read the Flyway history and the status counts."
  }
  assert {
    condition     = !can(regex("pg_stat_activity|pg_locks|pg_attribute|pg_constraint|SHOW |platform_accounts_count|shared_signup|dev_ai_access|virtualxid|unreadable_sessions|pg_backend_pid", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The narrow scope must not read sessions, locks, settings, columns, constraints or shared_signup."
  }
  assert {
    condition     = can(regex("START TRANSACTION READ ONLY", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("RAISE EXCEPTION", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("pg_auth_members", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("COMMIT;$", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The narrow scope must keep the read-only transaction, the privilege gate and the COMMIT."
  }
}

# Narrow, exact: after the gate, the rendered SQL must be exactly the two approved statements and COMMIT.
run "narrow_sql_is_exactly_the_approved_statements" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
    core_db_readonly_check_scope = "narrow"
  }
  assert {
    condition     = substr([for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], length([for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]) - length("SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20; SELECT s.ord, s.label, count(a.st) AS count FROM (VALUES (1, 'ACTIVE'), (2, 'INACTIVE'), (3, 'SUSPENDED'), (4, 'WITHDRAWN'), (5, '기타')) AS s(ord, label) LEFT JOIN (SELECT CASE WHEN status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN') THEN status ELSE '기타' END AS st FROM identity.platform_accounts) AS a ON a.st = s.label GROUP BY s.ord, s.label ORDER BY s.ord; COMMIT;"), -1) == "SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20; SELECT s.ord, s.label, count(a.st) AS count FROM (VALUES (1, 'ACTIVE'), (2, 'INACTIVE'), (3, 'SUSPENDED'), (4, 'WITHDRAWN'), (5, '기타')) AS s(ord, label) LEFT JOIN (SELECT CASE WHEN status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN') THEN status ELSE '기타' END AS st FROM identity.platform_accounts) AS a ON a.st = s.label GROUP BY s.ord, s.label ORDER BY s.ord; COMMIT;" && length(regexall("^START TRANSACTION READ ONLY; SET LOCAL lock_timeout = .3s.; SET LOCAL statement_timeout = .30s.; DO [$]gate[$] BEGIN", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 1
    error_message = "The narrow SQL after the gate must be exactly the flyway history query, the status count query and COMMIT (no extra column, table or catalog)."
  }
}

# Narrow: the rendered SQL is the gate, then the two approved queries, then COMMIT. Nothing else.
run "narrow_renders_only_approved_queries" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
    core_db_readonly_check_scope = "narrow"
  }
  assert {
    condition     = length(regexall("FROM identity[.]", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 2
    error_message = "The narrow scope must contain exactly two identity-table reads: flyway_schema_history and platform_accounts."
  }
  assert {
    condition     = can(regex("FROM identity[.]platform_accounts[)] AS a ON", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && !can(regex("platform_accounts[.]version|dev_ai_access|status_check|information_schema|pg_catalog", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The status query must read only the status column of platform_accounts, with no catalog reads."
  }
}

# Wide: the existing report queries stay, and every self-exclusion uses IS DISTINCT FROM (4 statements: 2 sessions, 1 lock, 1 virtualxid).
run "wide_keeps_extended_queries" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "core-db.internal.example"
      db_name                    = "platform"
      db_password_parameter_name = "/dev/platform/core-db-check/password"
      expected_db_user           = "core_readonly"
    }
    core_db_readonly_check_scope = "wide"
  }
  assert {
    condition     = can(regex("SHOW server_version; SHOW lock_timeout; SHOW statement_timeout;", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("platform_accounts_count", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("platform_accounts_status_check", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("FROM pg_stat_activity", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("FROM pg_locks l", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("virtualxid_held_cluster_wide_excl_self", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The wide scope must keep settings, counts, constraint presence, session and lock queries."
  }
  assert {
    condition     = length(regexall("pid IS DISTINCT FROM pg_backend_pid[(][)]", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 4 && length(regexall("pid <> pg_backend_pid", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) == 0
    error_message = "Every self-exclusion in the wide scope must use pid IS DISTINCT FROM pg_backend_pid() (sessions, locks, virtualxid), with no <> form."
  }
  assert {
    condition     = can(regex("START TRANSACTION READ ONLY", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("RAISE EXCEPTION", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("COMMIT;$", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The wide scope must keep the read-only transaction, the gate and the COMMIT."
  }
}

# Invalid scope values are rejected by the variable validation.
run "reject_bad_scope" {
  command = plan
  variables {
    core_db_readonly_check_scope = "all"
  }
  expect_failures = [var.core_db_readonly_check_scope]
}

# Default off stays zero resources in both scopes.
run "disabled_wide_creates_nothing" {
  command = plan
  variables {
    core_db_readonly_check_scope = "wide"
  }
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 0 && length(aws_iam_role.core_db_check_execution) == 0 && length(aws_security_group.core_db_check) == 0
    error_message = "With the check disabled, the wide scope must still create zero resources."
  }
}
