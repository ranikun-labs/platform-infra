mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/core/db-readonly-AbCdEf" }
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

# Default (disabled): no resources and no Secrets Manager lookup.
run "disabled_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.core_db_check) == 0 && length(aws_iam_role.core_db_check_execution) == 0 && length(aws_cloudwatch_log_group.core_db_check) == 0 && length(aws_iam_role_policy.core_db_check_execution) == 0 && length(data.aws_secretsmanager_secret.core_db_check) == 0
    error_message = "With core_db_readonly_check_enabled=false the check must create zero resources and read no secret."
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
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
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
    condition     = can(regex("\"valueFrom\":\"arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/core/db-readonly-AbCdEf:username::\"", aws_ecs_task_definition.core_db_check[0].container_definitions))
    error_message = "DB user must come from the read-only secret, not from plain environment."
  }
}

# Egress shape. No-inbound is checked statically (ingress is computed at plan, so tests cannot read it); see README.
run "security_group_has_no_inbound" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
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
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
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
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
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
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
    }, { subnet_ids = [] })
  }
  expect_failures = [aws_security_group.core_db_check, aws_ecs_task_definition.core_db_check]
}

run "enabled_without_secret_name_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = merge({
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
    }, { db_secret_name = "" })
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

run "reject_secret_arn_as_name" {
  command = plan
  variables {
    core_db_readonly_check = { db_secret_name = "arn:aws:secretsmanager:us-east-1:123456789012:secret:x" }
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

run "reject_bad_kms_key" {
  command = plan
  variables {
    core_db_readonly_check = { db_secret_kms_key_arn = "arn:aws:kms:us-east-1:123456789012:alias/example" }
  }
  expect_failures = [var.core_db_readonly_check]
}

run "reject_secret_from_other_account" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
    }
  }
  override_data {
    target = data.aws_secretsmanager_secret.core_db_check[0]
    values = { arn = "arn:aws:secretsmanager:us-east-1:999999999999:secret:ranikun/dev/core/db-readonly-AbCdEf" }
  }
  expect_failures = [aws_ecs_task_definition.core_db_check]
}

# Gate and read-only transaction: the SQL is checked as strings (mock provider cannot run psql). Live behavior is covered
# by tests/core-db-gate-repro.sh (real PostgreSQL 16), not by this file.
run "gate_and_read_only_transaction" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
      expected_db_user     = "core_readonly"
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
    condition     = can(regex("rolsuper", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("rolcreaterole", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("rolcreatedb", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("rds_superuser", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_table_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_any_column_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'INSERT'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'UPDATE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'DELETE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'TRUNCATE'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_schema_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_database_privilege", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("aclexplode", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("attacl", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("relacl", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("nspowner", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("relowner", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("pg_has_role", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'MEMBER'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'SET'", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("CASE WHEN a.grantee = 0", [for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must cover superuser/CREATEROLE/CREATEDB, rds_superuser membership, table and column write privileges, PUBLIC grants, CREATE, owners, and MEMBER/SET reachability of write grantees."
  }

  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].environment : e.name if e.name == "PGPASSWORD"]) == 0
    error_message = "The password must not be a plain environment variable; it must come from ECS secrets only."
  }

  assert {
    condition     = length([for x in jsondecode(aws_ecs_task_definition.core_db_check[0].container_definitions)[0].secrets : x.name if x.name == "PGPASSWORD"]) == 1
    error_message = "PGPASSWORD must be injected from Secrets Manager (secrets)."
  }
}

run "enabled_without_expected_user_fails" {
  command = plan
  variables {
    core_db_readonly_check_enabled = true
    core_db_readonly_check = {
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "core-db.internal.example"
      db_name              = "platform"
      db_secret_name       = "ranikun/dev/core/db-readonly"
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
