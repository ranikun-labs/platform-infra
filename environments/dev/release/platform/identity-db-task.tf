# DEV Identity DB V4~V6 check and migrate, one-shot (RPL-548). Off by default: with action = "" nothing is created.
# When on, it creates ONE task definition (RunTask by hand). No service, schedule, role, security group, log group,
# secret or DB user is created here. All of them are existing inputs.
#
# action = "check": one container (psql image). Read-only verdict for expected_version. VERDICT=PASS only when it passes.
# action = "migrate": three containers in one task, chained by dependsOn SUCCESS and a shared work volume:
#   identity-db-pre     (psql image)  verdict, runtime-vs-owner check, fetch V1..V6 at the pinned commit, sha256 check.
#   identity-db-flyway  (Flyway image, password from secrets only) migrate to version 6. The work volume is read-only here.
#   identity-db-post    (psql image, essential) re-check the files and the version-6 verdict. The only VERDICT=PASS line.
# If any container fails, the next one does not start, and the task has no successful post line. A missing post line is FAIL.
#
# Credentials: existing Secrets Manager secrets (JSON keys username and password), referenced by ARN from ECS "secrets".
# The user names are injected the same way, so no account name is written in this file or in state.
# Order and checks: see platform/README.md.

variable "identity_db_task" {
  description = "Inputs for the Identity DB check or migrate task. action = \"\" (default) creates nothing. Credentials are existing Secrets Manager secret ARNs (JSON keys username, password); no secret value or user name reaches state."
  sensitive   = true
  default     = {}
  type = object({
    action  = optional(string, "")
    db_host = optional(string, "")
    db_port = optional(number, 5432)
    db_name = optional(string, "")
    # Existing secret of the read-only user, used by "check".
    check_secret_arn = optional(string, "")
    # Existing secret of the identity schema owner (the migrate account). "migrate" logs in with it; both actions read its username as the owner name.
    migrate_secret_arn = optional(string, "")
    # Existing secret of the app runtime account. Empty = the migrate secret (DEV: same account). Only its username is read.
    runtime_secret_arn = optional(string, "")
    # Both images pinned by digest (no tags, no defaults). psql_image must contain psql. migrate_image is the Flyway CLI image.
    psql_image    = optional(string, "")
    migrate_image = optional(string, "")
    # sha256 of the RDS regional CA bundle (required input; the bundle is fetched at run time and compared).
    rds_ca_sha256 = optional(string, "")
    # Expected version before the run: 3..6. Check passes only when versions 1..expected succeeded and objects match it.
    expected_version = optional(number, 0)
    # Commit of platform-services that holds the V1..V6 files, and the sha256 of each file at that commit (no default).
    migration_commit_sha = optional(string, "")
    migration_sha256     = optional(map(string), {})
    # Existing resources passed in as inputs (not created here). RunTask network (public IP, subnets, security group) is
    # set at RunTask time and must be confirmed before a run (see README).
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
    condition     = var.identity_db_task.check_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z]{2}(-[a-z]+)+-[0-9]:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.identity_db_task.check_secret_arn))
    error_message = "check_secret_arn must be the full Secrets Manager secret ARN (ending in -XXXXXX). The JSON keys are referenced by the task, not here."
  }
  validation {
    condition     = var.identity_db_task.migrate_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z]{2}(-[a-z]+)+-[0-9]:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.identity_db_task.migrate_secret_arn))
    error_message = "migrate_secret_arn must be the full Secrets Manager secret ARN (ending in -XXXXXX)."
  }
  validation {
    condition     = var.identity_db_task.runtime_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z]{2}(-[a-z]+)+-[0-9]:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+-[A-Za-z0-9]{6}$", var.identity_db_task.runtime_secret_arn))
    error_message = "runtime_secret_arn must be the full Secrets Manager secret ARN (ending in -XXXXXX) or empty."
  }
  validation {
    condition = alltrue([for a in [var.identity_db_task.check_secret_arn, var.identity_db_task.migrate_secret_arn, var.identity_db_task.runtime_secret_arn] :
      a == "" || startswith(a, "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:")
    ])
    error_message = "Secret ARNs must be in this DEV account and region."
  }
  validation {
    condition     = var.identity_db_task.psql_image == "" || can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.identity_db_task.psql_image))
    error_message = "psql_image must be digest-pinned (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = var.identity_db_task.migrate_image == "" || can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.identity_db_task.migrate_image))
    error_message = "migrate_image must be digest-pinned (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = var.identity_db_task.rds_ca_sha256 == "" || can(regex("^[0-9a-f]{64}$", var.identity_db_task.rds_ca_sha256))
    error_message = "rds_ca_sha256 must be the lowercase sha256 (64 hex) of the RDS CA bundle."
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
  identity_action       = nonsensitive(var.identity_db_task.action)
  identity_is_migrate   = local.identity_action == "migrate"
  identity_psql_image   = nonsensitive(var.identity_db_task.psql_image)
  identity_flyway_image = nonsensitive(var.identity_db_task.migrate_image)
  # One login secret per run: check uses the read-only secret, migrate uses the migrate (owner) secret.
  identity_login_secret   = local.identity_is_migrate ? var.identity_db_task.migrate_secret_arn : var.identity_db_task.check_secret_arn
  identity_runtime_secret = var.identity_db_task.runtime_secret_arn != "" ? var.identity_db_task.runtime_secret_arn : var.identity_db_task.migrate_secret_arn
  identity_ca_url         = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  # "name:sha256,..." in name order, so a changed map changes the definition deterministically.
  identity_migration_sha256_list = join(",", [for k in sort(keys(var.identity_db_task.migration_sha256)) : "${k}:${var.identity_db_task.migration_sha256[k]}"])
  identity_family                = "dev-identity-db-task"
  # Read by the containers at start. A change here changes what the DB account runs, so review it like a privilege change.
  identity_script = file("${path.module}/identity-db-task.sh")
  identity_inputs_ready = (
    var.identity_db_task.db_host != "" &&
    var.identity_db_task.db_name != "" &&
    var.identity_db_task.check_secret_arn != "" &&
    var.identity_db_task.migrate_secret_arn != "" &&
    var.identity_db_task.psql_image != "" &&
    var.identity_db_task.rds_ca_sha256 != "" &&
    var.identity_db_task.expected_version != 0 &&
    var.identity_db_task.execution_role_arn != "" &&
    var.identity_db_task.log_group_name != "" &&
    var.identity_db_task.security_group_id != ""
  )
  identity_migrate_inputs_ready = (
    var.identity_db_task.migrate_image != "" &&
    var.identity_db_task.migration_commit_sha != "" &&
    length(var.identity_db_task.migration_sha256) == 6 &&
    var.identity_db_task.expected_version <= 5
  )
  # Same plain settings for every psql container. default_transaction_read_only makes the session read-only as well as the verdict transaction.
  identity_psql_env = [
    { name = "PGHOST", value = var.identity_db_task.db_host },
    { name = "PGPORT", value = tostring(var.identity_db_task.db_port) },
    { name = "PGDATABASE", value = var.identity_db_task.db_name },
    { name = "PGSSLMODE", value = "verify-full" },
    # Aurora Serverless v2 wakes from 0 ACU in about 15s (RPL-437). One 60s connect wait per try; the script retries 3 times.
    { name = "PGCONNECT_TIMEOUT", value = "60" },
    { name = "PGOPTIONS", value = "-c search_path=pg_catalog -c lock_timeout=3s -c default_transaction_read_only=on" },
    { name = "RDS_CA_URL", value = local.identity_ca_url },
    { name = "IDENTITY_RDS_CA_SHA256", value = var.identity_db_task.rds_ca_sha256 },
    { name = "IDENTITY_MIGRATION_SHA", value = var.identity_db_task.migration_commit_sha },
    { name = "IDENTITY_MIGRATION_SHA256", value = local.identity_migration_sha256_list },
  ]
  # Secrets: login user and password from the run's secret; owner name from the migrate secret; runtime name from the runtime secret.
  identity_psql_secrets = [
    { name = "IDENTITY_DB_USER", valueFrom = "${local.identity_login_secret}:username::" },
    { name = "IDENTITY_DB_PASSWORD", valueFrom = "${local.identity_login_secret}:password::" },
    { name = "IDENTITY_EXPECTED_OWNER", valueFrom = "${var.identity_db_task.migrate_secret_arn}:username::" },
    { name = "IDENTITY_RUNTIME_USER", valueFrom = "${local.identity_runtime_secret}:username::" },
  ]
  identity_log = {
    logDriver = "awslogs"
    options = {
      awslogs-group         = var.identity_db_task.log_group_name
      awslogs-region        = var.aws_region
      awslogs-stream-prefix = "identity-db-task"
    }
  }
  identity_work_mount_rw = { sourceVolume = "identity-work", containerPath = "/work", readOnly = false }
  identity_work_mount_ro = { sourceVolume = "identity-work", containerPath = "/work", readOnly = true }

  identity_check_container = {
    name       = "identity-db-check"
    image      = local.identity_psql_image
    essential  = true
    entryPoint = ["sh", "-c"]
    command    = [local.identity_script]
    environment = concat(local.identity_psql_env, [
      { name = "IDENTITY_STAGE", value = "check" },
      { name = "IDENTITY_EXPECTED_VERSION", value = tostring(var.identity_db_task.expected_version) },
      { name = "IDENTITY_DB_WORKDIR", value = "/tmp" },
      { name = "IDENTITY_DB_SCRATCH", value = "/tmp" },
    ])
    secrets          = local.identity_psql_secrets
    logConfiguration = local.identity_log
  }

  identity_pre_container = {
    name       = "identity-db-pre"
    image      = local.identity_psql_image
    essential  = false
    entryPoint = ["sh", "-c"]
    command    = [local.identity_script]
    environment = concat(local.identity_psql_env, [
      { name = "IDENTITY_STAGE", value = "pre" },
      { name = "IDENTITY_EXPECTED_VERSION", value = tostring(var.identity_db_task.expected_version) },
      { name = "IDENTITY_DB_WORKDIR", value = "/work" },
      { name = "IDENTITY_DB_SCRATCH", value = "/tmp" },
    ])
    secrets          = local.identity_psql_secrets
    mountPoints      = [local.identity_work_mount_rw]
    logConfiguration = local.identity_log
  }

  # The official Flyway CLI image. Its only secrets are the migrate account's username and password.
  # Connection timeouts: socketTimeout=120 and tcpKeepAlive so a silent network stall ends in an error, not a hang.
  # statement_timeout and idle_in_transaction_session_timeout end a stuck statement or a forgotten open transaction.
  identity_flyway_container = {
    name      = "identity-db-flyway"
    image     = local.identity_flyway_image
    essential = false
    dependsOn = [{ containerName = "identity-db-pre", condition = "SUCCESS" }]
    command   = ["migrate"]
    environment = [
      { name = "FLYWAY_URL", value = "jdbc:postgresql://${var.identity_db_task.db_host}:${tostring(var.identity_db_task.db_port)}/${var.identity_db_task.db_name}?sslmode=verify-full&sslrootcert=/work/rds-ca.pem&tcpKeepAlive=true&socketTimeout=120" },
      { name = "FLYWAY_SCHEMAS", value = "identity" },
      { name = "FLYWAY_LOCATIONS", value = "filesystem:/work/migrations" },
      { name = "FLYWAY_TARGET", value = "6" },
      { name = "FLYWAY_CLEAN_DISABLED", value = "true" },
      { name = "FLYWAY_CREATE_SCHEMAS", value = "false" },
      { name = "FLYWAY_BASELINE_ON_MIGRATE", value = "false" },
      { name = "FLYWAY_OUT_OF_ORDER", value = "false" },
      { name = "FLYWAY_VALIDATE_ON_MIGRATE", value = "true" },
      { name = "FLYWAY_CONNECT_RETRIES", value = "6" },
      { name = "FLYWAY_CONNECT_RETRIES_INTERVAL", value = "10" },
      { name = "FLYWAY_INIT_SQL", value = "SET lock_timeout = '3s'; SET statement_timeout = '60s'; SET idle_in_transaction_session_timeout = '60s';" },
      { name = "REDGATE_DISABLE_TELEMETRY", value = "true" },
    ]
    secrets = [
      { name = "FLYWAY_USER", valueFrom = "${var.identity_db_task.migrate_secret_arn}:username::" },
      { name = "FLYWAY_PASSWORD", valueFrom = "${var.identity_db_task.migrate_secret_arn}:password::" },
    ]
    mountPoints      = [local.identity_work_mount_ro]
    logConfiguration = local.identity_log
  }

  # Runs only after the Flyway container succeeded. Essential: when it exits, the task stops with it.
  identity_post_container = {
    name       = "identity-db-post"
    image      = local.identity_psql_image
    essential  = true
    dependsOn  = [{ containerName = "identity-db-flyway", condition = "SUCCESS" }]
    entryPoint = ["sh", "-c"]
    command    = [local.identity_script]
    environment = concat(local.identity_psql_env, [
      { name = "IDENTITY_STAGE", value = "post" },
      # The post stage always verifies version 6 (the script refuses any other value at post).
      { name = "IDENTITY_EXPECTED_VERSION", value = "6" },
      { name = "IDENTITY_DB_WORKDIR", value = "/work" },
      { name = "IDENTITY_DB_SCRATCH", value = "/tmp" },
    ])
    secrets          = local.identity_psql_secrets
    mountPoints      = [local.identity_work_mount_ro]
    logConfiguration = local.identity_log
  }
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
      error_message = "identity_db_task: db_host, db_name, check_secret_arn, migrate_secret_arn, psql_image, rds_ca_sha256, expected_version (3..6), execution_role_arn, log_group_name and security_group_id are required when action is set."
    }
    precondition {
      condition     = !local.identity_is_migrate || local.identity_migrate_inputs_ready
      error_message = "identity_db_task: migrate needs a digest-pinned migrate_image, migration_commit_sha, all six migration_sha256 entries, and expected_version 3..5 (6 has nothing to apply)."
    }
  }

  # Two filtered lists instead of a ternary: the two tuples have different lengths, which a conditional rejects.
  container_definitions = jsonencode(concat(
    [for c in [local.identity_pre_container, local.identity_flyway_container, local.identity_post_container] : c if local.identity_is_migrate],
    [for c in [local.identity_check_container] : c if !local.identity_is_migrate],
  ))

  dynamic "volume" {
    for_each = local.identity_is_migrate ? [1] : []
    content {
      name = "identity-work"
    }
  }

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
