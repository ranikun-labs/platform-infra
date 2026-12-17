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

run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_secretsmanager_secret.devai_grant_db) == 0 && length(aws_ecs_task_definition.devai_grant_db_bootstrap) == 0 && length(aws_security_group.devai_grant_db_bootstrap) == 0 && length(aws_cloudwatch_log_group.devai_grant_db_bootstrap) == 0
    error_message = "With devai_grant_db_bootstrap_enabled=false there must be no secret, task definition, security group or log group."
  }

  assert {
    condition     = length(aws_iam_role.devai_grant_db_bootstrap_execution) == 0 && length(aws_iam_role.devai_grant_db_bootstrap_task) == 0 && length(aws_iam_role_policy.devai_grant_db_bootstrap_task) == 0
    error_message = "With the bootstrap disabled there must be no role or policy."
  }

  assert {
    condition     = output.devai_grant_db_bootstrap_task_family == null && output.devai_grant_db_secret_arn == null
    error_message = "Outputs must be null while disabled."
  }
}

# Enabled (mock apply: provider is mocked, nothing reaches AWS, so computed values such as container JSON are known): one secret, one task definition, two roles, two policies, one log group, one dedicated SG with 4 egress rules.
run "enabled_plans_exact_resources" {
  command = apply

  variables {
    devai_grant_db_bootstrap_enabled = true
    devai_grant_db_bootstrap = {
      admin_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "dev-shared.cluster-example.us-east-1.rds.amazonaws.com"
      db_name              = "app"
    }
  }

  override_resource {
    target = aws_secretsmanager_secret.devai_grant_db[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_execution[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-execution"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_task[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-task"
    }
  }

  override_resource {
    target = aws_cloudwatch_log_group.devai_grant_db_bootstrap[0]
    values = {
      arn  = "arn:aws:logs:us-east-1:123456789012:log-group:/ecs/dev-devai-grant-db-bootstrap"
      name = "/ecs/dev-devai-grant-db-bootstrap"
    }
  }

  assert {
    condition     = length(aws_secretsmanager_secret.devai_grant_db) == 1 && length(aws_ecs_task_definition.devai_grant_db_bootstrap) == 1 && length(aws_cloudwatch_log_group.devai_grant_db_bootstrap) == 1 && length(aws_security_group.devai_grant_db_bootstrap) == 1
    error_message = "Enabled bootstrap must plan one secret, one task definition, one log group and one security group."
  }

  assert {
    condition     = length(aws_iam_role.devai_grant_db_bootstrap_execution) == 1 && length(aws_iam_role.devai_grant_db_bootstrap_task) == 1 && length(aws_iam_role_policy.devai_grant_db_bootstrap_execution) == 1 && length(aws_iam_role_policy.devai_grant_db_bootstrap_task) == 1
    error_message = "Enabled bootstrap must plan two roles and two inline policies (execution and task)."
  }

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.devai_grant_https) == 1 && length(aws_vpc_security_group_egress_rule.devai_grant_dns_udp) == 1 && length(aws_vpc_security_group_egress_rule.devai_grant_dns_tcp) == 1 && length(aws_vpc_security_group_egress_rule.devai_grant_db) == 1
    error_message = "The bootstrap security group must have exactly four egress rules (443, DNS UDP, DNS TCP, DB port) and no ingress resource type exists in this root."
  }

  assert {
    condition     = aws_secretsmanager_secret.devai_grant_db[0].name == "ranikun/dev/devai-grant/db-cli" && aws_secretsmanager_secret.devai_grant_db[0].recovery_window_in_days == 0
    error_message = "The grant secret must be ranikun/dev/devai-grant/db-cli with recovery_window_in_days = 0 (DEV rollback choice, see README)."
  }

  assert {
    condition     = aws_ecs_task_definition.devai_grant_db_bootstrap[0].family == "dev-devai-grant-db-bootstrap" && aws_ecs_task_definition.devai_grant_db_bootstrap[0].network_mode == "awsvpc"
    error_message = "Task definition must be the dedicated family in awsvpc mode."
  }

  assert {
    condition = toset(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].secrets[*].valueFrom) == toset([
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:username::",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf:password::",
    ])
    error_message = "Admin credentials must come only from the two keys of the admin secret (username, password) via ECS secrets."
  }

  assert {
    condition     = length([for e in jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].environment : e.name if can(regex("PASSWORD|USER", e.name))]) == 0
    error_message = "No password or user may be in the plain environment (only ECS secrets)."
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[0] == "sh" && can(regex("\\\\getenv grant_pw GRANT_PW", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "The password must reach psql through a psql \\getenv (environment), not argv."
  }

  assert {
    condition     = !can(regex("\\\\\\\\getenv", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "The psql meta-command must be written with a single backslash (\\getenv); a double backslash is not executed by psql."
  }

  assert {
    condition     = !can(regex("set -x|echo [^\\n]*GRANT_PW|--secret-string [^f]", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("--secret-string file://", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "The command must not trace (set -x), echo the grant password, or pass the secret value in argv (file:// only)."
  }

  assert {
    condition     = can(regex("GRANT CONNECT ON DATABASE :\"target_db\" TO dev_ai_grant_cli", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("GRANT USAGE ON SCHEMA identity TO dev_ai_grant_cli", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("GRANT SELECT ON identity.platform_accounts TO dev_ai_grant_cli", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("GRANT UPDATE \\(status, version, dev_ai_access, primary_email, updated_at\\) ON identity.platform_accounts TO dev_ai_grant_cli", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "Grant SQL must be exactly CONNECT, USAGE, SELECT on platform_accounts and UPDATE on the five allowed columns."
  }

  assert {
    condition     = !can(regex("GRANT (DELETE|INSERT|ALL|CREATE|TRUNCATE|REFERENCES|TRIGGER)|GRANT SELECT ON ALL|GRANT [A-Z ]+ TO PUBLIC", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "The bootstrap SQL must not grant DELETE, INSERT, ALL, CREATE, TRUNCATE, TRIGGER, REFERENCES, broad SELECT or anything to PUBLIC."
  }

  assert {
    condition     = can(regex("ON_ERROR_STOP=1", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("BEGIN;", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) && can(regex("ROLLBACK;", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2]))
    error_message = "psql must run with ON_ERROR_STOP=1 and the verification must roll back."
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].logConfiguration.logDriver == "awslogs"
    error_message = "Logs must go to the awslogs driver (verification output only)."
  }
}

# Task role: PutSecretValue and DescribeSecret on the grant secret only.
run "task_role_is_one_secret_write" {
  command = apply

  variables {
    devai_grant_db_bootstrap_enabled = true
    devai_grant_db_bootstrap = {
      admin_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "dev-shared.cluster-example.us-east-1.rds.amazonaws.com"
      db_name              = "app"
    }
  }

  override_resource {
    target = aws_secretsmanager_secret.devai_grant_db[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_execution[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-execution"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_task[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-task"
    }
  }

  override_resource {
    target = aws_cloudwatch_log_group.devai_grant_db_bootstrap[0]
    values = {
      arn  = "arn:aws:logs:us-east-1:123456789012:log-group:/ecs/dev-devai-grant-db-bootstrap"
      name = "/ecs/dev-devai-grant-db-bootstrap"
    }
  }

  assert {
    condition     = sort(jsondecode(aws_iam_role_policy.devai_grant_db_bootstrap_task[0].policy).Statement[0].Action) == sort(["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue", "secretsmanager:DescribeSecret", "secretsmanager:UpdateSecretVersionStage"]) && jsondecode(aws_iam_role_policy.devai_grant_db_bootstrap_task[0].policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf"]
    error_message = "Task role may only Get/Put/Describe and UpdateSecretVersionStage on the one grant secret."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.devai_grant_db_bootstrap_execution[0].policy).Statement[0].Resource == ["arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"] && jsondecode(aws_iam_role_policy.devai_grant_db_bootstrap_execution[0].policy).Statement[0].Action == ["secretsmanager:GetSecretValue"]
    error_message = "Execution role reads the admin secret only (GetSecretValue on its exact ARN) for ECS injection."
  }

  assert {
    condition     = !can(regex("db-cli", aws_iam_role_policy.devai_grant_db_bootstrap_execution[0].policy))
    error_message = "The execution role must not read the grant CLI secret."
  }
  # RPL-537 separation: the task role (grant secret only) and the execution role (admin secret only) share no grant.
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.devai_grant_db_bootstrap_task[0].policy).Statement) == 1 && !can(regex("shared-db-admin", aws_iam_role_policy.devai_grant_db_bootstrap_task[0].policy))
    error_message = "Task role policy must be one statement on the grant secret and must not name the admin secret (admin secret is ECS-injected via the execution role only)."
  }

  assert {
    condition     = aws_iam_role.devai_grant_db_bootstrap_task[0].arn != aws_iam_role.devai_grant_db_bootstrap_execution[0].arn && !can(regex("db-cli", aws_iam_role.devai_grant_db_bootstrap_execution[0].arn))
    error_message = "Task role and execution role must be different roles."
  }

  assert {
    condition     = aws_ecs_task_definition.devai_grant_db_bootstrap[0].task_role_arn == aws_iam_role.devai_grant_db_bootstrap_task[0].arn && aws_ecs_task_definition.devai_grant_db_bootstrap[0].execution_role_arn == aws_iam_role.devai_grant_db_bootstrap_execution[0].arn
    error_message = "Task definition must wire the task role and the execution role to their own roles (not swapped)."
  }
}

run "enabled_without_admin_secret_fails" {
  command = plan

  variables {
    devai_grant_db_bootstrap_enabled = true
    devai_grant_db_bootstrap = {
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "dev-shared.cluster-example.us-east-1.rds.amazonaws.com"
      db_name              = "app"
    }
  }

  expect_failures = [aws_secretsmanager_secret.devai_grant_db]
}

run "reject_tag_image" {
  command = plan

  variables {
    devai_grant_db_bootstrap = {
      image = "postgres:16-alpine"
    }
  }

  expect_failures = [var.devai_grant_db_bootstrap]
}

run "reject_admin_arn_without_suffix" {
  command = plan

  variables {
    devai_grant_db_bootstrap = {
      admin_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin"
    }
  }

  expect_failures = [var.devai_grant_db_bootstrap]
}

# RPL-537 R4: script contract (invariants I1-I7, README "불변조건"). Markers occur once in the script (functions are defined once and called from the main flow).
# The main flow is the text after "# ---- main". Order checks split the text on the next call site.
run "bootstrap_script_contract" {
  command = apply

  variables {
    devai_grant_db_bootstrap_enabled = true
    devai_grant_db_bootstrap = {
      admin_secret_arn     = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/shared-db-admin-AbCdEf"
      vpc_id               = "vpc-0123456789abcdef0"
      vpc_cidr_ipv4        = "10.0.0.0/16"
      subnet_ids           = ["subnet-0123456789abcdef0"]
      db_security_group_id = "sg-0123456789abcdef0"
      db_host              = "dev-shared.cluster-example.us-east-1.rds.amazonaws.com"
      db_name              = "app"
    }
  }

  override_resource {
    target = aws_secretsmanager_secret.devai_grant_db[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_execution[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-execution"
    }
  }

  override_resource {
    target = aws_iam_role.devai_grant_db_bootstrap_task[0]
    values = {
      arn = "arn:aws:iam::123456789012:role/dev-devai-grant-db-bootstrap-task"
    }
  }

  override_resource {
    target = aws_cloudwatch_log_group.devai_grant_db_bootstrap[0]
    values = {
      arn  = "arn:aws:logs:us-east-1:123456789012:log-group:/ecs/dev-devai-grant-db-bootstrap"
      name = "/ecs/dev-devai-grant-db-bootstrap"
    }
  }

  assert {
    condition     = alltrue([for m in ["put-secret-value", "<<'SQL_BOOTSTRAP'", "<<'SQL_VERIFY'", "update-secret-version-stage", "# ---- main", "promote_to()", "lock_open()", "lock_assert()", "\ncreate)\n", "\nverify)\n", "\nrecover-pending)\n"] : length(split(m, jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) == 2])
    error_message = "Each structural marker must occur exactly once in the script."
  }

  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "MODE=\"$(printenv MODE || true)\"") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "create|verify|recover-pending) ;;") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "step_fail mode") && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "rotate")
    error_message = "I2: MODE comes only from the environment (create, verify, recover-pending); anything else fails. No rotation mode."
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "--version-stages AWSCURRENT") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "--version-stages AWSPENDING --client-request-token \"$RUN_ID\"")
    error_message = "I4: the only put is AWSPENDING with ClientRequestToken = run id. Nothing writes AWSCURRENT directly."
  }

  assert {
    condition     = strcontains(split("put-secret-value", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "lock_assert put-pending-secret") && strcontains(split("<<'SQL_BOOTSTRAP'", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "lock_assert db-create-role") && strcontains(split("update-secret-version-stage", split("promote_to()", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "lock_assert promote-awscurrent")
    error_message = "I4: every write (put, DB transaction, promote) is preceded by lock_assert."
  }

  assert {
    condition     = strcontains(split("lock_assert put-pending-secret", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "lock_open") && strcontains(split("lock_assert put-pending-secret", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "log-suppress-preflight") && strcontains(split("lock_assert put-pending-secret", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "create-precheck-role") && strcontains(split("lock_assert put-pending-secret", split("\ncreate)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "create-precheck-secret")
    error_message = "create: lock, role-absent check, no-version check and log preflight all run before the first write."
  }

  assert {
    condition     = !strcontains(split("\nrecover-pending)\n", split("\nverify)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "lock_assert") && !strcontains(split("\nrecover-pending)\n", split("\nverify)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "promote_to") && !strcontains(split("\nrecover-pending)\n", split("\nverify)\n", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[1])[0], "put-secret-value")
    error_message = "verify writes nothing."
  }

  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "SET LOCAL log_statement = 'none';\nSET LOCAL log_min_error_statement = 'panic';") && length(split("SET LOCAL log_statement = 'none';\n", split("CREATE ROLE dev_ai_grant_cli WITH LOGIN", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[0])) == 2 && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "not suppressed (")
    error_message = "I6: SET LOCAL log_statement='none' runs as a top-level statement (ON_ERROR_STOP aborts on refusal) before CREATE ROLE. No warn-and-continue."
  }

  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "password authentication failed for user \"dev_ai_grant_cli\"") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "sqlstate=28P01") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "LOGIN_RESULT=error")
    error_message = "I3: only the 28P01 server message counts as auth failure; everything else is an error."
  }

  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "--output json > \"$W/describe.json\"") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "if type != \"object\" then error(") && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "keys(VersionIdsToStages")
    error_message = "I7: DescribeSecret VersionIdsToStages is parsed as an object with jq (no JMESPath array filter)."
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "FINDING") && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "RAISE NOTICE 'INFO") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "FAIL SECURITY DEFINER function executable by the role") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "FAIL function executable by the role") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "ARRAY['SELECT', 'INSERT', 'UPDATE', 'REFERENCES']") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "FAIL OWNER_GATE TEMP")
    error_message = "I5: every privilege finding raises; column check includes SELECT; functions and SECURITY DEFINER fail."
  }

  assert {
    condition = alltrue([
      for m in ["PASS CREATE TEMP TABLE denied", "PASS CREATE ROLE denied", "PASS INSERT denied", "PASS DELETE denied", "PASS UPDATE disallowed column denied", "PASS SELECT other identity table denied", "PASS SELECT ... FOR UPDATE and UPDATE of the 5 allowed columns", "PASS verify", "PASS recovery", "PASS complete"] :
      strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], m)
    ])
    error_message = "Behaviour probes and the named PASS lines must be in the script."
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "shared-db-admin") && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "AdminSecret")
    error_message = "The admin secret must never appear in the bootstrap command."
  }
}
