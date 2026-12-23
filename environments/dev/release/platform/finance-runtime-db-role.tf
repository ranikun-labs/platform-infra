# DEV Finance runtime DB role, one-shot create or drop (RPL-343). Gives the Finance app its own DB login with the table
# privileges it needs, so it stops using the shared DEV admin secret.
# OFF by default: with action = "" nothing is created. When on it creates ONE resource, a task definition that is run by
# hand (RunTask). No service, schedule, role, security group, log group or secret: existing ones are passed in as inputs.
# Order: put both secrets in the Finance execution role and its boundary, "create", run once, check, back to "". To undo:
# point the app back to the old secret, stop its tasks, "drop", run once, back to "".
#
# This task WRITES to the shared DEV database with the admin credential. What limits it:
#   1. One transaction. Any error or failed check rolls everything back. There is no retry and no "alter if it exists".
#   2. After the grants, the role's effective privileges (own, PUBLIC and column level) must equal the list below exactly,
#      and it may reach no sequence and no SECURITY DEFINER function (that runs with its owner's rights) outside the system
#      schemas. PostgreSQL only warns when a grant has no effect, so the grants alone prove nothing.
#   3. The password is set with \password: psql sends a hash, so the server log never gets the clear value.
#   4. The SQL and the image are fixed here, not inputs. Review a change to either like a privilege change.

variable "finance_runtime_db_role" {
  description = "One-shot create or drop of the Finance runtime DB role. action = \"\" (default) creates nothing. No credentials here: secrets are referenced by ARN and their values are never read into state."
  sensitive   = true
  default     = {}
  type = object({
    action             = optional(string, "")
    db_host            = optional(string, "")
    db_port            = optional(number, 5432)
    db_name            = optional(string, "")
    admin_secret_arn   = optional(string, "")
    runtime_secret_arn = optional(string, "")
    execution_role_arn = optional(string, "")
    log_group_name     = optional(string, "")
    security_group_id  = optional(string, "")
  })
  validation {
    condition     = contains(["", "create", "drop"], var.finance_runtime_db_role.action)
    error_message = "action must be \"\" (off), \"create\" or \"drop\"."
  }
  validation {
    condition     = var.finance_runtime_db_role.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.finance_runtime_db_role.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.finance_runtime_db_role.db_port >= 1 && var.finance_runtime_db_role.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.finance_runtime_db_role.db_name == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.finance_runtime_db_role.db_name))
    error_message = "db_name must be a plain lowercase identifier. It is embedded in the SQL."
  }
  validation {
    condition     = var.finance_runtime_db_role.admin_secret_arn == "" || can(regex("^arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/shared-db-admin-[A-Za-z0-9]{6}$", var.finance_runtime_db_role.admin_secret_arn))
    error_message = "admin_secret_arn must be the exact base ARN of ranikun/dev/shared-db-admin in this account and region (no JSON-key or version suffix)."
  }
  validation {
    condition     = var.finance_runtime_db_role.runtime_secret_arn == "" || can(regex("^arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/finance/db-runtime-[A-Za-z0-9]{6}$", var.finance_runtime_db_role.runtime_secret_arn))
    error_message = "runtime_secret_arn must be the exact base ARN of ranikun/dev/finance/db-runtime in this account and region (no JSON-key or version suffix)."
  }
  validation {
    condition     = contains(["", "arn:aws:iam::${var.aws_account_id}:role/ranikun-finance-dev-api-execution"], var.finance_runtime_db_role.execution_role_arn)
    error_message = "execution_role_arn must be the existing Finance DEV execution role."
  }
  validation {
    condition     = contains(["", "/ecs/ranikun-finance-dev-api"], var.finance_runtime_db_role.log_group_name)
    error_message = "log_group_name must be the existing Finance DEV log group (the execution role can write only there)."
  }
  validation {
    condition     = var.finance_runtime_db_role.security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.finance_runtime_db_role.security_group_id))
    error_message = "security_group_id must be a security group ID (sg-...) or empty."
  }
}

locals {
  finance_role_action = nonsensitive(var.finance_runtime_db_role.action)
  finance_role_name   = "finance_runtime"
  # postgres:16-alpine by digest (linux/amd64 on X86_64 Fargate). Not an input: the image receives the admin credential.
  finance_role_image = "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6"
  # Statements finance-harness-be issues per table (V1..V5, PostgreSQL store). Extend it together with the app. No DDL, no
  # flyway_schema_history (Flyway is off in the service), no sequence (identity columns need no grant for INSERT).
  finance_role_grants = {
    journals                    = ["SELECT", "INSERT", "UPDATE"]
    investment_journals         = ["SELECT", "INSERT", "UPDATE"]
    study_journals              = ["SELECT", "INSERT", "UPDATE"]
    study_open_questions        = ["SELECT", "INSERT", "DELETE"]
    journal_idempotency_records = ["SELECT", "INSERT"]
    journal_retrospectives      = ["SELECT", "INSERT"]
  }
  finance_role_grant_sql  = join("\n", [for t, p in local.finance_role_grants : "GRANT ${join(", ", p)} ON finance.${t} TO ${local.finance_role_name};"])
  finance_role_revoke_sql = join("\n", [for t, p in local.finance_role_grants : "REVOKE ALL ON finance.${t} FROM ${local.finance_role_name};"])
  finance_role_expected   = join(", ", flatten([for t, p in local.finance_role_grants : [for x in p : "('finance.${t}', '${x}')"]]))

  finance_role_create_sql = <<-SQL
    BEGIN;
    SET LOCAL lock_timeout = '3s';
    SET LOCAL statement_timeout = '30s';
    CREATE ROLE ${local.finance_role_name} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS CONNECTION LIMIT 25;
    \password ${local.finance_role_name}
    GRANT CONNECT ON DATABASE ${var.finance_runtime_db_role.db_name} TO ${local.finance_role_name};
    GRANT USAGE ON SCHEMA finance TO ${local.finance_role_name};
    ${indent(0, local.finance_role_grant_sql)}
    DO $check$
    DECLARE bad text;
    BEGIN
      IF EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.member WHERE r.rolname = '${local.finance_role_name}') THEN
        RAISE EXCEPTION 'check: the role is a member of another role';
      END IF;
      IF NOT has_database_privilege('${local.finance_role_name}', current_database(), 'CONNECT') OR NOT has_schema_privilege('${local.finance_role_name}', 'finance', 'USAGE') THEN
        RAISE EXCEPTION 'check: CONNECT or schema USAGE was not granted';
      END IF;
      IF has_database_privilege('${local.finance_role_name}', current_database(), 'CREATE') THEN
        RAISE EXCEPTION 'check: the role can create schemas';
      END IF;
      SELECT string_agg(nspname, ', ') INTO bad FROM pg_namespace WHERE has_schema_privilege('${local.finance_role_name}', oid, 'CREATE');
      IF bad IS NOT NULL THEN RAISE EXCEPTION 'check: the role can create objects in: %', bad; END IF;
      WITH expected(tab, priv) AS (VALUES ${local.finance_role_expected}),
      actual AS (
        SELECT n.nspname || '.' || c.relname AS tab, p.priv
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        CROSS JOIN (VALUES ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE'), ('TRUNCATE'), ('REFERENCES'), ('TRIGGER')) p(priv)
        WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND n.nspname <> 'information_schema' AND n.nspname !~ '^pg_'
          AND has_schema_privilege('${local.finance_role_name}', n.oid, 'USAGE')
          AND (has_table_privilege('${local.finance_role_name}', c.oid, p.priv)
            OR (p.priv IN ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES') AND has_any_column_privilege('${local.finance_role_name}', c.oid, p.priv)))
      ),
      diff AS (
        SELECT 'missing ' || priv || ' on ' || tab AS d FROM (SELECT * FROM expected EXCEPT SELECT * FROM actual) m
        UNION ALL SELECT 'unexpected ' || priv || ' on ' || tab FROM (SELECT * FROM actual EXCEPT SELECT * FROM expected) u
        UNION ALL SELECT 'unexpected use of sequence ' || n.nspname || '.' || c.relname
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname <> 'information_schema' AND n.nspname !~ '^pg_' AND has_schema_privilege('${local.finance_role_name}', n.oid, 'USAGE')
          AND CASE WHEN c.relkind = 'S' THEN has_sequence_privilege('${local.finance_role_name}', c.oid, 'USAGE, SELECT, UPDATE') ELSE false END
        UNION ALL SELECT 'unexpected EXECUTE on SECURITY DEFINER ' || f.oid::regprocedure
        FROM pg_proc f JOIN pg_namespace n ON n.oid = f.pronamespace
        WHERE f.prosecdef AND n.nspname <> 'information_schema' AND n.nspname !~ '^pg_'
          AND has_schema_privilege('${local.finance_role_name}', n.oid, 'USAGE') AND has_function_privilege('${local.finance_role_name}', f.oid, 'EXECUTE')
      )
      SELECT string_agg(d, '; ' ORDER BY d) INTO bad FROM diff;
      IF bad IS NOT NULL THEN RAISE EXCEPTION 'check: privileges differ: %', bad; END IF;
    END $check$;
    COMMIT;
  SQL

  # Explicit revokes, not DROP OWNED: a CREATEROLE admin that is no superuser may not run DROP OWNED for another role.
  # DROP ROLE fails, and everything rolls back, when the role still owns or can use anything else.
  finance_role_drop_sql = <<-SQL
    BEGIN;
    SET LOCAL lock_timeout = '3s';
    SET LOCAL statement_timeout = '30s';
    DO $check$ BEGIN
      IF EXISTS (SELECT 1 FROM pg_stat_activity WHERE usename = '${local.finance_role_name}') THEN
        RAISE EXCEPTION 'check: the role still has open sessions, stop the Finance tasks first';
      END IF;
    END $check$;
    ${indent(0, local.finance_role_revoke_sql)}
    REVOKE ALL ON SCHEMA finance FROM ${local.finance_role_name};
    REVOKE ALL ON DATABASE ${var.finance_runtime_db_role.db_name} FROM ${local.finance_role_name};
    DROP ROLE ${local.finance_role_name};
    COMMIT;
  SQL

  finance_role_sql = local.finance_role_action == "drop" ? local.finance_role_drop_sql : local.finance_role_create_sql
  # create: the secret must name this role and hold a long printable password. The password reaches psql on stdin (the
  # \password prompt reads it twice when there is no terminal), never as an argument. After the commit the new role logs in
  # with the same secret the app will use. A failed login leaves the role in place: run "drop", fix the secret, "create".
  finance_role_create_command = <<-SH
    set -eu
    trap 'rc=$?; [ $rc -eq 0 ] && echo VERDICT=PASS || echo VERDICT=FAIL' EXIT
    echo "TARGET host=$PGHOST db=$PGDATABASE schema=finance role=${local.finance_role_name} action=create"
    [ "$RUNTIME_USER" = ${local.finance_role_name} ] || { echo "check: the secret username must be ${local.finance_role_name}"; exit 1; }
    case "$RUNTIME_PASSWORD" in *[!A-Za-z0-9_-]*) echo "check: the password may only use A-Z a-z 0-9 _ -"; exit 1;; esac
    [ "$${#RUNTIME_PASSWORD}" -ge 32 ] || { echo "check: the password must have at least 32 characters"; exit 1; }
    wget -q -O /tmp/rds-ca.pem "$RDS_CA_URL"
    printf '%s\n' "$ROLE_SQL" > /tmp/role.sql
    printf '%s\n%s\n' "$RUNTIME_PASSWORD" "$RUNTIME_PASSWORD" | psql -X -q -v ON_ERROR_STOP=1 -f /tmp/role.sql > /dev/null
    [ "$(PGUSER="$RUNTIME_USER" PGPASSWORD="$RUNTIME_PASSWORD" psql -X -q -A -t -c 'SELECT count(*) >= 0 FROM finance.journals')" = t ]
    echo "login check ok"
  SH
  finance_role_drop_command   = <<-SH
    set -eu
    trap 'rc=$?; [ $rc -eq 0 ] && echo VERDICT=PASS || echo VERDICT=FAIL' EXIT
    echo "TARGET host=$PGHOST db=$PGDATABASE schema=finance role=${local.finance_role_name} action=drop"
    wget -q -O /tmp/rds-ca.pem "$RDS_CA_URL"
    printf '%s\n' "$ROLE_SQL" > /tmp/role.sql
    psql -X -q -v ON_ERROR_STOP=1 -f /tmp/role.sql > /dev/null
  SH
}

resource "aws_ecs_task_definition" "finance_runtime_db_role" {
  count                    = local.finance_role_action == "" ? 0 : 1
  family                   = "dev-finance-runtime-db-role"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = var.finance_runtime_db_role.execution_role_arn
  # Turning the action off deregisters the revision, so no task with the admin credential stays runnable.
  skip_destroy = false

  lifecycle {
    precondition {
      condition = alltrue([for v in [
        var.finance_runtime_db_role.db_host, var.finance_runtime_db_role.db_name, var.finance_runtime_db_role.admin_secret_arn,
        var.finance_runtime_db_role.execution_role_arn, var.finance_runtime_db_role.log_group_name, var.finance_runtime_db_role.security_group_id,
      ] : v != ""]) && (local.finance_role_action == "drop" || var.finance_runtime_db_role.runtime_secret_arn != "")
      error_message = "finance_runtime_db_role: db_host, db_name, admin_secret_arn, execution_role_arn, log_group_name and security_group_id are required when action is set, and runtime_secret_arn for \"create\"."
    }
  }

  container_definitions = jsonencode([{
    name      = "finance-runtime-db-role"
    image     = local.finance_role_image
    essential = true
    command   = ["sh", "-c", local.finance_role_action == "drop" ? local.finance_role_drop_command : local.finance_role_create_command]
    environment = [
      { name = "PGHOST", value = var.finance_runtime_db_role.db_host },
      { name = "PGPORT", value = tostring(var.finance_runtime_db_role.db_port) },
      { name = "PGDATABASE", value = var.finance_runtime_db_role.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      # The DEV Aurora cluster pauses when idle and takes about 15s to wake up (RPL-437). One long wait, no retry loop.
      { name = "PGCONNECT_TIMEOUT", value = "60" },
      # A function or operator planted in another schema is never used by the checks.
      { name = "PGOPTIONS", value = "-c search_path=pg_catalog" },
      { name = "RDS_CA_URL", value = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem" },
      { name = "ROLE_SQL", value = local.finance_role_sql },
    ]
    secrets = concat([
      { name = "PGUSER", valueFrom = "${var.finance_runtime_db_role.admin_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${var.finance_runtime_db_role.admin_secret_arn}:password::" },
      ], [for k, j in local.finance_role_action == "create" ? { RUNTIME_USER = "username", RUNTIME_PASSWORD = "password" } : {} :
      { name = k, valueFrom = "${var.finance_runtime_db_role.runtime_secret_arn}:${j}::" }
    ])
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = var.finance_runtime_db_role.log_group_name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "runtime-db-role"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "db-role-${local.finance_role_action}" })
}

output "finance_runtime_db_role_run" {
  description = "Task definition revision ARN and security group for the manual RunTask; null while off."
  sensitive   = true
  value = local.finance_role_action != "" ? {
    task_definition   = aws_ecs_task_definition.finance_runtime_db_role[0].arn
    security_group_id = var.finance_runtime_db_role.security_group_id
  } : null
}
