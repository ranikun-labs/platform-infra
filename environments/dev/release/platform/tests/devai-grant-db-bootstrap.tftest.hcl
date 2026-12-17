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

# RPL-537 R2: script contract. Markers occur once in the script (functions are defined once and called from the main flow).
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
    condition     = alltrue([for m in ["put-secret-value", "<<'SQL_BOOTSTRAP'", "<<'SQL_VERIFY'", "update-secret-version-stage", "# ---- main", "db_rotate()", "promote_to()"] : length(split(m, jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])) == 2])
    error_message = "Each structural marker must occur exactly once in the script."
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "--version-stages AWSCURRENT") && strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "--version-stages AWSPENDING")
    error_message = "The only put is AWSPENDING. Nothing writes AWSCURRENT directly."
  }

  assert {
    condition     = strcontains(split("<<'SQL_BOOTSTRAP'", split("db_rotate()", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "put-secret-value") && strcontains(split("login_check \"$GRANT_PW\"", split("db_rotate()", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "COMMIT;") && strcontains(split("login_check \"$GRANT_PW\"", split("db_rotate()", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "<<'SQL_BOOTSTRAP'")
    error_message = "Rotation order: PutSecretValue (AWSPENDING) -> psql bootstrap with COMMIT -> login check."
  }

  assert {
    condition     = strcontains(split("promote_to \"$PENDING_VID\"", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "db_rotate")
    error_message = "Main flow: rotation runs before promotion of the pending version."
  }

  assert {
    condition     = strcontains(split("db_rotate", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "PASS no-op") && strcontains(split("db_rotate", split("# ---- main", jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2])[1])[0], "promote_to \"$pend_vid\"")
    error_message = "No-op and recovery must exit before any rotation step."
  }

  assert {
    condition = alltrue([
      for m in ["step_fail put-pending-secret", "step_fail db-alter-grant-and-catalog-facts", "step_fail verify-login-as-dev_ai_grant_cli", "step_fail promote-awscurrent", "step_fail no-op-privilege-drift", "step_fail pending-privilege-drift", "step_fail \"read-$1-secret\"", "step_fail \"parse-$1-secret\""] :
      strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], m)
    ])
    error_message = "Every failure path must call step_fail with a named step (no-op drift, pending drift, read error, rotation steps, promote)."
  }

  assert {
    condition = alltrue([
      for m in ["PASS no-op", "PASS recovery", "PASS complete", "exit 0"] : strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], m)
    ])
    error_message = "Success paths must print their named PASS line."
  }

  assert {
    condition = alltrue([
      for m in ["PASS column privileges = exactly UPDATE on the 5 allowed columns", "PASS table privileges = exactly SELECT on identity.platform_accounts", "PASS schema privileges = exactly USAGE on identity", "PASS database privileges = exactly CONNECT", "PASS role memberships = 0", "PASS owned objects = 0", "PASS role CREATE on identity = false", "FINDING % identity function", "FINDING % SECURITY DEFINER", "FAIL OWNER_GATE CREATE on schema public reachable", "FAIL OWNER_GATE TEMP on database reachable", "user-object privileges (incl. PUBLIC)", "PASS grant pattern SELECT ... FOR UPDATE", "PASS grant pattern UPDATE of the 5 allowed columns (rolled back)", "PASS admin CREATE ROLE denied"] :
      strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], m)
    ])
    error_message = "Catalog facts, ownership, function findings, grant-pattern probes and denials must be in the script."
  }

  assert {
    condition     = !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "shared-db-admin") && !strcontains(jsondecode(aws_ecs_task_definition.devai_grant_db_bootstrap[0].container_definitions)[0].command[2], "AdminSecret")
    error_message = "The admin secret must never appear in the bootstrap command."
  }
}
