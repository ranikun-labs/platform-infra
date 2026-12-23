# DEV Finance DB Flyway history one-shot check (RPL-343). Prints the Flyway history of the Finance schema with a PASS/FAIL
# verdict per row. No DB user is created: it connects once with the existing shared DEV admin secret and lowers itself to
# read access.
# OFF by default: with the flag false nothing is created. When on it creates ONE resource, a task definition that is run by
# hand (RunTask). No service, no schedule, no new role, no new security group, no new log group and no new secret: the
# existing Finance execution role, security group and log group are passed in as inputs.
#
# This credential can write, so writes are blocked twice inside the session, and either failure stops the check:
#   1. START TRANSACTION READ ONLY (and PGOPTIONS makes every transaction of the session read only by default).
#   2. SET LOCAL ROLE pg_read_all_data: from then on the session has read privileges only. AWS does not document whether
#      its admin role may switch to this role, so a refusal is a FAIL. There is no fallback to the admin privileges.
# PGOPTIONS also fixes search_path to pg_catalog, so a function or operator planted in another schema (public, for example)
# is never used by the check and cannot fake its result.
# The SQL and the image are fixed here, not inputs: both decide what happens to the admin credential. Review a change to
# either like a privilege change.

variable "finance_db_oneshot_check_enabled" {
  type        = bool
  default     = false
  description = "Create the one-shot Finance DB Flyway check task definition. false (default) creates nothing."
}

variable "finance_db_oneshot_check" {
  description = "Inputs for the one-shot Finance DB Flyway check. Required only when enabled. No credentials here: the secret is referenced by ARN and its value is never read into state."
  sensitive   = true
  default     = {}
  type = object({
    db_host            = optional(string, "")
    db_port            = optional(number, 5432)
    db_name            = optional(string, "")
    schema_name        = optional(string, "")
    admin_secret_arn   = optional(string, "")
    execution_role_arn = optional(string, "")
    log_group_name     = optional(string, "")
    security_group_id  = optional(string, "")
  })
  validation {
    condition     = var.finance_db_oneshot_check.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.finance_db_oneshot_check.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.finance_db_oneshot_check.db_port >= 1 && var.finance_db_oneshot_check.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.finance_db_oneshot_check.db_name == "" || can(regex("^[A-Za-z_][A-Za-z0-9_]{0,62}$", var.finance_db_oneshot_check.db_name))
    error_message = "db_name must be a plain identifier (no credentials or query string)."
  }
  validation {
    condition     = var.finance_db_oneshot_check.schema_name == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.finance_db_oneshot_check.schema_name))
    error_message = "schema_name must be a plain lowercase identifier. It is embedded in the SQL, so no quotes or dots."
  }
  validation {
    condition     = var.finance_db_oneshot_check.admin_secret_arn == "" || can(regex("^arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/shared-db-admin-[A-Za-z0-9]{6}$", var.finance_db_oneshot_check.admin_secret_arn))
    error_message = "admin_secret_arn must be the exact base ARN of ranikun/dev/shared-db-admin in this account and region (no JSON-key or version suffix)."
  }
  validation {
    condition     = contains(["", "arn:aws:iam::${var.aws_account_id}:role/ranikun-finance-dev-api-execution"], var.finance_db_oneshot_check.execution_role_arn)
    error_message = "execution_role_arn must be the existing Finance DEV execution role. This check does not accept another role."
  }
  validation {
    condition     = contains(["", "/ecs/ranikun-finance-dev-api"], var.finance_db_oneshot_check.log_group_name)
    error_message = "log_group_name must be the existing Finance DEV log group (the execution role can write only there)."
  }
  validation {
    condition     = var.finance_db_oneshot_check.security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.finance_db_oneshot_check.security_group_id))
    error_message = "security_group_id must be a security group ID (sg-...) or empty."
  }
}

locals {
  finance_oneshot_enabled = var.finance_db_oneshot_check_enabled ? 1 : 0
  finance_oneshot_family  = "dev-finance-db-oneshot-check"
  finance_oneshot_history = "${var.finance_db_oneshot_check.schema_name}.flyway_schema_history"
  # postgres:16-alpine (same digest as the Core check). Resolves to linux/amd64 on X86_64 Fargate. Not an input: the image
  # receives the admin credential.
  finance_oneshot_image = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
  # Expected Flyway history (V1..V5 of finance-harness-be, all success=true).
  finance_expected = [
    { version = "1", checksum = 1099700561 },
    { version = "2", checksum = -1888573139 },
    { version = "3", checksum = -2035693257 },
    { version = "4", checksum = 364885604 },
    { version = "5", checksum = 882677658 },
  ]
  finance_expected_values = join(", ", [for e in local.finance_expected : "('${e.version}', ${e.checksum})"])
  # Gate: read-only transaction, lowered role without write access, then "missing:" for an absent schema or table so it is
  # not confused with a privilege or connection problem.
  # Query: one SELECT on flyway_schema_history ordered by installed_rank. A row gets PASS only when its version is in the
  # expected list with the same checksum and success=true, and the history has exactly the expected number of rows with
  # distinct versions. Any other row, or a missing expected version, gives FAIL.
  # Exception: when Flyway creates the schema itself it writes one row first (type SCHEMA, rank 0, no version, no
  # checksum). That exact row is printed as SCHEMA and not counted, so a correct database is not reported as FAIL.
  finance_oneshot_session_sql = "START TRANSACTION READ ONLY; SET LOCAL lock_timeout = '3s'; SET LOCAL statement_timeout = '30s'; SET LOCAL ROLE pg_read_all_data; DO $gate$ BEGIN IF current_setting('transaction_read_only') <> 'on' THEN RAISE EXCEPTION 'gate: the transaction is not read only'; END IF; IF current_user <> 'pg_read_all_data' OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND (rolsuper OR rolcreaterole OR rolcreatedb)) THEN RAISE EXCEPTION 'gate: the session was not lowered to the read-only role'; END IF; IF to_regnamespace('${var.finance_db_oneshot_check.schema_name}') IS NULL THEN RAISE EXCEPTION 'missing: the schema does not exist in this database'; END IF; IF to_regclass('${local.finance_oneshot_history}') IS NULL THEN RAISE EXCEPTION 'missing: flyway_schema_history does not exist in the schema'; END IF; IF has_table_privilege(current_user, '${local.finance_oneshot_history}', 'INSERT') OR has_table_privilege(current_user, '${local.finance_oneshot_history}', 'UPDATE') OR has_table_privilege(current_user, '${local.finance_oneshot_history}', 'DELETE') OR has_table_privilege(current_user, '${local.finance_oneshot_history}', 'TRUNCATE') THEN RAISE EXCEPTION 'gate: the lowered role can still write flyway_schema_history'; END IF; END $gate$; WITH expected(version, checksum) AS (VALUES ${local.finance_expected_values}), history AS (SELECT installed_rank, version, checksum, success, (type = 'SCHEMA' AND installed_rank = 0 AND version IS NULL AND checksum IS NULL AND success) AS schema_row FROM ${local.finance_oneshot_history}), hist AS (SELECT * FROM history WHERE NOT schema_row) SELECT h.installed_rank, h.version, h.checksum, h.success, CASE WHEN h.schema_row THEN 'SCHEMA' WHEN e.version IS NOT NULL AND h.checksum = e.checksum AND h.success AND (SELECT count(*) FROM hist) = ${length(local.finance_expected)} AND (SELECT count(DISTINCT version) FROM hist) = ${length(local.finance_expected)} THEN 'PASS' ELSE 'FAIL' END AS result FROM history h LEFT JOIN expected e ON e.version = h.version ORDER BY h.installed_rank; COMMIT;"
}

resource "aws_ecs_task_definition" "finance_db_oneshot" {
  count                    = local.finance_oneshot_enabled
  family                   = local.finance_oneshot_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = var.finance_db_oneshot_check.execution_role_arn
  # Explicitly not kept: turning the flag off deregisters the revision, so no task with the admin credential stays runnable.
  skip_destroy = false

  lifecycle {
    precondition {
      condition = alltrue([for v in [
        var.finance_db_oneshot_check.db_host, var.finance_db_oneshot_check.db_name, var.finance_db_oneshot_check.schema_name,
        var.finance_db_oneshot_check.admin_secret_arn, var.finance_db_oneshot_check.execution_role_arn,
        var.finance_db_oneshot_check.log_group_name, var.finance_db_oneshot_check.security_group_id,
      ] : v != ""])
      error_message = "finance_db_oneshot_check: db_host, db_name, schema_name, admin_secret_arn, execution_role_arn, log_group_name and security_group_id are all required when finance_db_oneshot_check_enabled is true."
    }
  }

  container_definitions = jsonencode([{
    name      = "finance-db-oneshot-check"
    image     = local.finance_oneshot_image
    essential = true
    # Order: TARGET line, RDS CA bundle (fail-closed), one psql session (ON_ERROR_STOP=1), VERDICT line. Output goes to a
    # file first: VERDICT=PASS only when psql exits 0, every row is PASS and the PASS count is the expected one.
    # The DB user comes from the secret, so TARGET does not print it. Nothing here refers to the password.
    command = ["sh", "-c", "echo \"TARGET host=$PGHOST db=$PGDATABASE schema=$TARGET_SCHEMA role=pg_read_all_data\"; wget -q -O /tmp/rds-ca.pem \"$RDS_CA_URL\" && psql -X -q -A -t -F '|' -v ON_ERROR_STOP=1 -c \"$SESSION_SQL\" > /tmp/flyway-check.out; rc=$?; cat /tmp/flyway-check.out; pass=$(grep -c '|PASS$' /tmp/flyway-check.out); fail=$(grep -c '|FAIL$' /tmp/flyway-check.out); if [ $rc -eq 0 ] && [ \"$pass\" = \"${length(local.finance_expected)}\" ] && [ \"$fail\" = 0 ]; then echo 'VERDICT=PASS'; else echo 'VERDICT=FAIL'; exit 1; fi"]
    environment = [
      { name = "PGHOST", value = var.finance_db_oneshot_check.db_host },
      { name = "PGPORT", value = tostring(var.finance_db_oneshot_check.db_port) },
      { name = "PGDATABASE", value = var.finance_db_oneshot_check.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      # The DEV Aurora cluster pauses when idle and takes about 15s to wake up (RPL-437). One long wait, no retry loop.
      { name = "PGCONNECT_TIMEOUT", value = "60" },
      { name = "PGOPTIONS", value = "-c default_transaction_read_only=on -c search_path=pg_catalog" },
      { name = "TARGET_SCHEMA", value = var.finance_db_oneshot_check.schema_name },
      { name = "RDS_CA_URL", value = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem" },
      { name = "SESSION_SQL", value = local.finance_oneshot_session_sql },
    ]
    secrets = [
      { name = "PGUSER", valueFrom = "${var.finance_db_oneshot_check.admin_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${var.finance_db_oneshot_check.admin_secret_arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = var.finance_db_oneshot_check.log_group_name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "db-oneshot-check"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "db-readonly-check" })
}

output "finance_db_oneshot_check_run" {
  description = "Task definition revision ARN and security group for the manual RunTask of the one-shot check; null while disabled."
  sensitive   = true
  value = local.finance_oneshot_enabled == 1 ? {
    task_definition   = aws_ecs_task_definition.finance_db_oneshot[0].arn
    security_group_id = var.finance_db_oneshot_check.security_group_id
  } : null
}
