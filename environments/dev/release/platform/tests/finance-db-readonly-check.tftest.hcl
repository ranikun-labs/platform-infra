mock_provider "aws" {
  # Other modules in this root use policy documents; this mock only covers them. The finance IAM policies use jsonencode.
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

# Default (disabled): no resources, no outputs.
run "disabled_creates_nothing" {
  command = plan
  assert {
    condition     = length(aws_ecs_task_definition.finance_db_check) == 0 && length(aws_iam_role.finance_db_check_execution) == 0 && length(aws_cloudwatch_log_group.finance_db_check) == 0 && length(aws_iam_role_policy.finance_db_check_execution) == 0
    error_message = "With finance_db_readonly_check_enabled=false the check must create zero resources (task, role, log group, inline policy)."
  }
  assert {
    condition     = length(aws_security_group.finance_db_check) == 0 && length(aws_vpc_security_group_egress_rule.finance_check_https) == 0 && length(aws_vpc_security_group_egress_rule.finance_check_db) == 0
    error_message = "With the check disabled there must be no security group or egress rules."
  }
  assert {
    condition     = output.finance_db_readonly_check_task_family == null && output.finance_db_readonly_check_security_group_id == null
    error_message = "Outputs must be null while disabled."
  }
}

# Enabled: one task definition, one role, one inline policy, one log group, one dedicated security group; awsvpc; no task role.
run "enabled_plans_resources" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      schema_name                = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
      expected_db_user           = "finance_readonly"
    }
  }
  assert {
    condition     = length(aws_ecs_task_definition.finance_db_check) == 1 && length(aws_iam_role.finance_db_check_execution) == 1 && length(aws_cloudwatch_log_group.finance_db_check) == 1 && length(aws_iam_role_policy.finance_db_check_execution) == 1 && length(aws_security_group.finance_db_check) == 1
    error_message = "Enabled check must plan exactly one task definition, role, log group, inline policy and security group."
  }
  assert {
    condition     = aws_ecs_task_definition.finance_db_check[0].network_mode == "awsvpc" && aws_ecs_task_definition.finance_db_check[0].family == "dev-finance-db-readonly-check"
    error_message = "Task definition must be awsvpc with the dedicated family."
  }
  assert {
    condition     = aws_ecs_task_definition.finance_db_check[0].task_role_arn == null
    error_message = "The check must have no task role (psql calls no AWS API)."
  }
  assert {
    condition     = aws_cloudwatch_log_group.finance_db_check[0].name == "/ecs/dev-finance-db-readonly-check"
    error_message = "Log group must be the dedicated /ecs/<family> group."
  }
  assert {
    condition     = can(regex("verify-full", aws_ecs_task_definition.finance_db_check[0].container_definitions)) && can(regex("truststore.pki.rds.amazonaws.com/us-east-1/us-east-1-bundle.pem", aws_ecs_task_definition.finance_db_check[0].container_definitions))
    error_message = "Command must use verify-full and the regional RDS CA bundle."
  }
  assert {
    condition     = can(regex("postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6", aws_ecs_task_definition.finance_db_check[0].container_definitions))
    error_message = "Image must be the digest-pinned postgres:16-alpine index."
  }
  assert {
    condition     = output.finance_db_readonly_check_task_family == "dev-finance-db-readonly-check"
    error_message = "The task family output must be exposed when enabled."
  }
}

# Egress (inbound zero is checked statically: the ingress set is unknown at plan under the mock provider).
# Egress: 443 to any IPv4, DNS (UDP and TCP) to the VPC CIDR, DB port to the DB security group only.
run "security_group_ports" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      schema_name                = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
      expected_db_user           = "finance_readonly"
    }
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.finance_check_https[0].from_port == 443 && aws_vpc_security_group_egress_rule.finance_check_https[0].to_port == 443 && aws_vpc_security_group_egress_rule.finance_check_https[0].cidr_ipv4 == "0.0.0.0/0" && aws_vpc_security_group_egress_rule.finance_check_https[0].ip_protocol == "tcp"
    error_message = "Egress must be TCP 443 only to IPv4 any."
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.finance_check_dns_udp[0].from_port == 53 && aws_vpc_security_group_egress_rule.finance_check_dns_udp[0].ip_protocol == "udp" && aws_vpc_security_group_egress_rule.finance_check_dns_udp[0].cidr_ipv4 == "10.0.0.0/16" && aws_vpc_security_group_egress_rule.finance_check_dns_tcp[0].ip_protocol == "tcp" && aws_vpc_security_group_egress_rule.finance_check_dns_tcp[0].cidr_ipv4 == "10.0.0.0/16"
    error_message = "DNS egress must be port 53 UDP and TCP, limited to the VPC CIDR."
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.finance_check_db[0].referenced_security_group_id == "sg-0123456789abcdef0" && aws_vpc_security_group_egress_rule.finance_check_db[0].from_port == 5432 && aws_vpc_security_group_egress_rule.finance_check_db[0].to_port == 5432 && aws_vpc_security_group_egress_rule.finance_check_db[0].cidr_ipv4 == null
    error_message = "DB egress must target only the DB security group on the DB port, not a CIDR."
  }
}

# IAM: exactly three statements. SSM read on the one parameter, KMS decrypt only via SSM, logs to this group only.
run "iam_allows_only_parameter_read_and_log_write" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      schema_name                = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
      expected_db_user           = "finance_readonly"
    }
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement) == 3
    error_message = "The execution policy must have exactly three statements."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[0].Action == ["ssm:GetParameters"] && jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[0].Resource == ["arn:aws:ssm:us-east-1:123456789012:parameter/dev/finance/db-check/password"]
    error_message = "SSM statement must allow only ssm:GetParameters on the one password parameter ARN."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[1].Action == ["kms:Decrypt"] && jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[1].Condition.StringEquals["kms:ViaService"] == "ssm.us-east-1.amazonaws.com"
    error_message = "KMS statement must allow only kms:Decrypt and only when called through SSM in this region."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[2].Action == ["logs:CreateLogStream", "logs:PutLogEvents"] && jsondecode(aws_iam_role_policy.finance_db_check_execution[0].policy).Statement[2].Resource == ["arn:aws:logs:us-east-1:123456789012:log-group:/ecs/dev-finance-db-readonly-check:*"]
    error_message = "Log statement must allow only create-stream and put-events on this task's own log group."
  }
  assert {
    condition     = jsondecode(aws_iam_role.finance_db_check_execution[0].assume_role_policy).Statement[0].Principal.Service == "ecs-tasks.amazonaws.com"
    error_message = "Only the ECS tasks service may assume the execution role."
  }
}

# Command: one READ ONLY transaction, one gate, one schema query ordered by installed_rank, expected values, PGPASSWORD via secrets only.
run "gate_query_and_verdict" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      schema_name                = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
      expected_db_user           = "finance_readonly"
    }
  }
  assert {
    condition     = can(regex("ON_ERROR_STOP=1 -c", jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].command[2])) && can(regex("SESSION_SQL", jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].command[2])) && can(regex("VERDICT=PASS", jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].command[2]))
    error_message = "The command must run one psql session with ON_ERROR_STOP=1 and print a VERDICT line."
  }
  assert {
    condition     = can(regex("START TRANSACTION READ ONLY", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("COMMIT;", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The session must run inside one explicit START TRANSACTION READ ONLY ... COMMIT block."
  }
  assert {
    condition     = can(regex("current_user <> 'finance_readonly'", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_schema_privilege\\(current_user, 'finance', 'USAGE'\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'finance.flyway_schema_history', 'SELECT'", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must require the expected user, USAGE on the schema and SELECT on flyway_schema_history."
  }
  assert {
    condition     = can(regex("rolsuper", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("pg_auth_members", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("'INSERT'", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("has_schema_privilege\\(current_user, 'finance', 'CREATE'\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The gate must cover privileged attributes, zero role memberships, table and column write privileges, and CREATE."
  }
  assert {
    condition     = can(regex("FROM finance.flyway_schema_history\\b", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("ORDER BY h.installed_rank", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The single data query must read flyway_schema_history ordered by installed_rank."
  }
  assert {
    condition     = strcontains([for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0], "(type = 'SCHEMA' AND installed_rank = 0 AND version IS NULL AND checksum IS NULL AND success) AS schema_row")
    error_message = "Only the exact row Flyway writes when it creates the schema may be left out of the count."
  }
  assert {
    condition     = startswith(jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].command[2], "echo \"TARGET host=$PGHOST db=$PGDATABASE schema=$TARGET_SCHEMA user=$PGUSER\"; wget ") && !strcontains(jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].command[2], "PGPASSWORD")
    error_message = "The command must print the target (host, db, schema, user) before the download and the connection, and never use the password."
  }
  assert {
    condition     = [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "TARGET_SCHEMA"] == ["finance"] && [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "PGCONNECT_TIMEOUT"] == ["60"]
    error_message = "TARGET_SCHEMA must be the checked schema, and the connect timeout must cover a paused Aurora cluster (60s)."
  }
  assert {
    condition     = can(regex("\\('1', 1099700561\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("\\('2', -1888573139\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("\\('3', -2035693257\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("\\('4', 364885604\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0])) && can(regex("\\('5', 882677658\\)", [for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.value if e.name == "SESSION_SQL"][0]))
    error_message = "The expected list must contain V1..V5 with the agreed checksums."
  }
  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].environment : e.name if e.name == "PGPASSWORD"]) == 0 && length([for x in jsondecode(aws_ecs_task_definition.finance_db_check[0].container_definitions)[0].secrets : x.name if x.name == "PGPASSWORD"]) == 1
    error_message = "PGPASSWORD must come from ECS secrets only, never a plain environment variable."
  }
}

run "enabled_without_schema_fails" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
      expected_db_user           = "finance_readonly"
    }
  }
  expect_failures = [aws_security_group.finance_db_check, aws_ecs_task_definition.finance_db_check]
}

run "enabled_without_expected_user_fails" {
  command = plan
  variables {
    finance_db_readonly_check_enabled = true
    finance_db_readonly_check = {
      vpc_id                     = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4              = "10.0.0.0/16"
      subnet_ids                 = ["subnet-0123456789abcdef0"]
      db_security_group_id       = "sg-0123456789abcdef0"
      db_host                    = "finance-db.internal.example"
      db_name                    = "finance"
      schema_name                = "finance"
      db_password_parameter_name = "/dev/finance/db-check/password"
    }
  }
  expect_failures = [aws_security_group.finance_db_check, aws_ecs_task_definition.finance_db_check]
}

run "reject_bad_schema_name" {
  command = plan
  variables {
    finance_db_readonly_check = { schema_name = "finance; drop schema x" }
  }
  expect_failures = [var.finance_db_readonly_check]
}

run "reject_tag_image" {
  command = plan
  variables {
    finance_db_readonly_check = { image = "postgres:16-alpine" }
  }
  expect_failures = [var.finance_db_readonly_check]
}
