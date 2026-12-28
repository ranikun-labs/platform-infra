# DEV Identity DB V4~V6 check and migrate, one-shot (RPL-548). Off by default: with action = "" nothing is created.
# When on, it creates ONE resource: a task definition that is run by hand (RunTask). No service, schedule, role, security
# group, log group, secret or DB user is created here. All of them are existing inputs, and their values never reach state.
# Order (see platform/README.md): plan -> Owner approval -> register the task (action = "check") -> RunTask check ->
# read the result -> snapshot -> action = "migrate" -> RunTask migrate (separate approval) -> check -> "" (deregister).
#
# action = "check": READ ONLY transaction. Prints fixed labels, counts, versions and checksums. Exit != 0 when the state is
#   not exactly "versions 1..expected_version succeeded and the objects match".
# action = "migrate": the same verdict, then Flyway migrate to version 6 (V1..V6 fetched from a pinned platform-services
#   commit, each sha256 checked), then the same verdict for version 6. Success is printed only when all of it passed.
# The image is digest-pinned. The migrate image must contain BOTH flyway and psql (UNKNOWN until checked: see README).

variable "identity_db_task" {
  description = "Inputs for the Identity DB check or migrate task. action = \"\" (default) creates nothing. No secret values here: passwords are SSM parameter names, read by ECS at start and never stored in state."
  sensitive   = true
  default     = {}
  type = object({
    action  = optional(string, "")
    db_host = optional(string, "")
    db_port = optional(number, 5432)
    db_name = optional(string, "")
    # The read-only user for "check" and its SSM SecureString parameter name (starts with /, not an ARN).
    check_db_user                 = optional(string, "")
    check_password_parameter_name = optional(string, "")
    # The owner user of the identity schema for "migrate" (also the owner that "check" compares against), and its parameter.
    migrate_db_user = optional(string, "")
    # The runtime (app) account. Equal to migrate_db_user in DEV; a different one stops migrate before any change.
    runtime_db_user                 = optional(string, "")
    migrate_password_parameter_name = optional(string, "")
    # Flyway CLI image pinned by digest, and it must also contain psql (UNKNOWN until verified; no default on purpose).
    migrate_image = optional(string, "")
    # Expected version before the run: 3..6. Check passes only when versions 1..expected succeeded and objects match it.
    expected_version = optional(number, 0)
    # Commit of platform-services that holds the V1..V6 files, and the sha256 of each file at that commit (no default).
    migration_commit_sha = optional(string, "")
    migration_sha256     = optional(map(string), {})
    # Existing resources passed in as inputs (not created here).
    execution_role_arn = optional(string, "")
    log_group_name     = optional(string, "")
    security_group_id  = optional(string, "")
  })
  validation {
    condition     = contains(["", "check", "migrate"], var.identity_db_task.action)
    error_message = "action must be \"\" (off), \"check\" or \"migrate\"."
  }
  validation {
    condition     = var.identity_db_task.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.identity_db_task.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.identity_db_task.db_port >= 1 && var.identity_db_task.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.identity_db_task.db_name == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.identity_db_task.db_name))
    error_message = "db_name must be a plain lowercase identifier. It is embedded in the environment."
  }
  validation {
    condition     = var.identity_db_task.check_db_user == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.identity_db_task.check_db_user))
    error_message = "check_db_user must be a plain role name (the read-only user)."
  }
  validation {
    condition     = var.identity_db_task.migrate_db_user == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.identity_db_task.migrate_db_user))
    error_message = "migrate_db_user must be a plain role name (the identity schema owner)."
  }
  validation {
    condition     = var.identity_db_task.runtime_db_user == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.identity_db_task.runtime_db_user))
    error_message = "runtime_db_user must be a plain role name (the app runtime account)."
  }
  validation {
    condition     = var.identity_db_task.check_password_parameter_name == "" || can(regex("^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", var.identity_db_task.check_password_parameter_name))
    error_message = "check_password_parameter_name must be an SSM parameter name starting with / (not an ARN)."
  }
  validation {
    condition     = var.identity_db_task.migrate_password_parameter_name == "" || can(regex("^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", var.identity_db_task.migrate_password_parameter_name))
    error_message = "migrate_password_parameter_name must be an SSM parameter name starting with / (not an ARN)."
  }
  validation {
    condition     = var.identity_db_task.migrate_image == "" || can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.identity_db_task.migrate_image))
    error_message = "migrate_image must be digest-pinned (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = contains([0, 3, 4, 5, 6], var.identity_db_task.expected_version)
    error_message = "expected_version must be 3..6 (0 = not set; the task refuses to run without it)."
  }
  validation {
    condition     = var.identity_db_task.migration_commit_sha == "" || can(regex("^[0-9a-f]{40}$", var.identity_db_task.migration_commit_sha))
    error_message = "migration_commit_sha must be a full lowercase 40-hex commit SHA."
  }
  validation {
    condition     = length(var.identity_db_task.migration_sha256) == 0 || toset(keys(var.identity_db_task.migration_sha256)) == toset(["V1__identity_schema.sql", "V2__refresh_session_single_account.sql", "V3__carelog_registration_operation.sql", "V4__account_status_lifecycle.sql", "V5__dev_ai_access_eligibility.sql", "V6__shared_signup.sql"])
    error_message = "migration_sha256 must have exactly the six keys V1__identity_schema.sql ... V6__shared_signup.sql."
  }
  validation {
    condition     = alltrue([for v in values(var.identity_db_task.migration_sha256) : can(regex("^[0-9a-f]{64}$", v))])
    error_message = "Each migration_sha256 value must be a lowercase sha256 hex (64 characters)."
  }
  validation {
    condition     = var.identity_db_task.execution_role_arn == "" || startswith(var.identity_db_task.execution_role_arn, "arn:aws:iam::${var.aws_account_id}:role/")
    error_message = "execution_role_arn must be an existing IAM role ARN in this DEV account."
  }
  validation {
    condition     = var.identity_db_task.log_group_name == "" || can(regex("^/ecs/[A-Za-z0-9_./-]+$", var.identity_db_task.log_group_name))
    error_message = "log_group_name must be an existing /ecs/... log group."
  }
  validation {
    condition     = var.identity_db_task.security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.identity_db_task.security_group_id))
    error_message = "security_group_id must be a security group ID (sg-...) or empty."
  }
}

locals {
  identity_action     = nonsensitive(var.identity_db_task.action)
  identity_is_migrate = local.identity_action == "migrate"
  # postgres:16-alpine by digest, the same digest as the existing Core read-only check (contains psql).
  identity_check_image = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
  identity_image       = local.identity_is_migrate ? nonsensitive(var.identity_db_task.migrate_image) : local.identity_check_image
  # One user and one password per run: the action picks which pair is referenced. The other pair is not in the definition.
  identity_db_user            = local.identity_is_migrate ? var.identity_db_task.migrate_db_user : var.identity_db_task.check_db_user
  identity_password_parameter = local.identity_is_migrate ? var.identity_db_task.migrate_password_parameter_name : var.identity_db_task.check_password_parameter_name
  identity_password_arn       = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.identity_password_parameter}"
  identity_ca_url             = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  # "name:sha256,..." in name order, so a changed map changes the definition deterministically.
  identity_migration_sha256_list = join(",", [for k in sort(keys(var.identity_db_task.migration_sha256)) : "${k}:${var.identity_db_task.migration_sha256[k]}"])
  identity_family                = "dev-identity-db-task"
  # Read by the task at start. A change here changes the script the DB user runs, so review it like a privilege change.
  identity_script = file("${path.module}/identity-db-task.sh")
  identity_inputs_ready = (
    var.identity_db_task.db_host != "" &&
    var.identity_db_task.db_name != "" &&
    var.identity_db_task.check_db_user != "" &&
    var.identity_db_task.check_password_parameter_name != "" &&
    var.identity_db_task.migrate_db_user != "" &&
    var.identity_db_task.runtime_db_user != "" &&
    var.identity_db_task.expected_version != 0 &&
    var.identity_db_task.execution_role_arn != "" &&
    var.identity_db_task.log_group_name != "" &&
    var.identity_db_task.security_group_id != ""
  )
  identity_migrate_inputs_ready = (
    var.identity_db_task.migrate_password_parameter_name != "" &&
    var.identity_db_task.migrate_image != "" &&
    var.identity_db_task.migration_commit_sha != "" &&
    length(var.identity_db_task.migration_sha256) == 6 &&
    var.identity_db_task.expected_version <= 5
  )
}

resource "aws_ecs_task_definition" "identity_db_task" {
  count                    = local.identity_action == "" ? 0 : 1
  family                   = local.identity_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = var.identity_db_task.execution_role_arn
  # Turning the action off deregisters the revision, so no task that can write stays runnable.
  skip_destroy = false

  lifecycle {
    precondition {
      condition     = local.identity_inputs_ready
      error_message = "identity_db_task: db_host, db_name, check_db_user, check_password_parameter_name, migrate_db_user, runtime_db_user, expected_version (3..6), execution_role_arn, log_group_name and security_group_id are required when action is set."
    }
    precondition {
      condition     = !local.identity_is_migrate || local.identity_migrate_inputs_ready
      error_message = "identity_db_task: migrate needs migrate_password_parameter_name, a digest-pinned migrate_image, migration_commit_sha, all six migration_sha256 entries, and expected_version 3..5 (6 has nothing to apply)."
    }
  }

  container_definitions = jsonencode([{
    name       = "identity-db-task"
    image      = local.identity_image
    essential  = true
    entryPoint = ["sh", "-c"]
    command    = [local.identity_script]
    environment = [
      { name = "IDENTITY_DB_ACTION", value = local.identity_action },
      { name = "IDENTITY_EXPECTED_VERSION", value = tostring(var.identity_db_task.expected_version) },
      { name = "IDENTITY_EXPECTED_OWNER", value = var.identity_db_task.migrate_db_user },
      { name = "IDENTITY_RUNTIME_USER", value = var.identity_db_task.runtime_db_user },
      { name = "IDENTITY_DB_USER", value = local.identity_db_user },
      { name = "PGUSER", value = local.identity_db_user },
      { name = "PGHOST", value = var.identity_db_task.db_host },
      { name = "PGPORT", value = tostring(var.identity_db_task.db_port) },
      { name = "PGDATABASE", value = var.identity_db_task.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      # Aurora Serverless v2 wakes from 0 ACU in about 15s (RPL-437). One 60s connect wait per try; the script retries 3 times.
      { name = "PGCONNECT_TIMEOUT", value = "60" },
      # lock_timeout 3s on every psql connection. Search path pinned so no function from another schema is used.
      { name = "PGOPTIONS", value = "-c search_path=pg_catalog -c lock_timeout=3s" },
      { name = "RDS_CA_URL", value = local.identity_ca_url },
      { name = "IDENTITY_MIGRATION_SHA", value = var.identity_db_task.migration_commit_sha },
      { name = "IDENTITY_MIGRATION_SHA256", value = local.identity_migration_sha256_list },
    ]
    # Only the password is a secret. It is referenced by parameter name and never written into this definition or state.
    secrets = [
      { name = "IDENTITY_DB_PASSWORD", valueFrom = local.identity_password_arn },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = var.identity_db_task.log_group_name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "identity-db-task"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "identity-db-${local.identity_action}" })
}

output "identity_db_task_run" {
  description = "Task definition revision ARN and security group for a manual RunTask of the Identity DB check or migrate; null while off."
  sensitive   = true
  value = local.identity_action != "" ? {
    task_definition   = aws_ecs_task_definition.identity_db_task[0].arn
    security_group_id = var.identity_db_task.security_group_id
    log_group_name    = var.identity_db_task.log_group_name
  } : null
}
