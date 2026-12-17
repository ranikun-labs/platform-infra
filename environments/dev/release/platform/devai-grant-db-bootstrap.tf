# DEV DevAI Grant CLI DB user bootstrap (RPL-537). Owner approved: one least-privilege Aurora role for the grant CLI
# (dev_ai_grant_cli), its own Secrets Manager secret, and a one-off Fargate task that creates the role and writes its password.
# OFF by default (devai_grant_db_bootstrap_enabled = false): no secret, role, task definition, log group or security group is planned.
# Grants (the only ones): CONNECT on the DEV database, USAGE on schema identity, SELECT on identity.platform_accounts,
# UPDATE on five of its columns (status, version, dev_ai_access, primary_email, updated_at). No DELETE, INSERT, DDL, other
# schemas, other tables or admin privilege. Basis: platform-services commit 31c4c82 (file path and line numbers in README) SELECT ... FOR UPDATE + UPDATE of those columns.
#
# Terraform never holds the password: the secret has NO secret_version. The task generates the password inside the container
# and writes it with PutSecretValue. The DEV admin secret is injected only into this task (ECS valueFrom, execution role read).
# The CLI operator role never gets the admin secret. No service, no schedule, no inbound rule. The task is started by hand
# (RunTask) after the Owner approval. See README "DevAI Grant CLI DB 사용자 bootstrap".

variable "devai_grant_db_bootstrap_enabled" {
  type        = bool
  default     = false
  description = "RPL-537: create the grant CLI DB secret, bootstrap task definition, roles, log group and security group. false (default) creates nothing."
}

variable "devai_grant_db_bootstrap" {
  description = "Inputs for the grant CLI DB bootstrap task. Required only when devai_grant_db_bootstrap_enabled is true. No passwords here: the admin secret is referenced by ARN and the grant password is generated in the container."
  sensitive   = true
  default     = {}
  type = object({
    # Same digest-pinned postgres:16-alpine index as the Core DB read-only check (psql 16 supports \getenv).
    image                              = optional(string, "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6")
    admin_secret_arn                   = optional(string, "")
    vpc_id                             = optional(string, "")
    vpc_cidr_ipv4                      = optional(string, "")
    subnet_ids                         = optional(list(string), [])
    db_security_group_id               = optional(string, "")
    db_port                            = optional(number, 5432)
    db_host                            = optional(string, "")
    db_name                            = optional(string, "")
    execution_permissions_boundary_arn = optional(string, null)
    task_permissions_boundary_arn      = optional(string, null)
    log_retention_days                 = optional(number, 14)
  })
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.devai_grant_db_bootstrap.image))
    error_message = "image must be a digest-pinned reference (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.admin_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@!-]+-[A-Za-z0-9]{6}$", var.devai_grant_db_bootstrap.admin_secret_arn))
    error_message = "admin_secret_arn must be the full Secrets Manager secret ARN of the existing DEV admin secret (with its 6-character suffix), or empty. Do not pass the grant CLI secret here."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.vpc_id == "" || can(regex("^vpc-[0-9a-f]{8}([0-9a-f]{9})?$", var.devai_grant_db_bootstrap.vpc_id))
    error_message = "vpc_id must be a VPC ID (vpc-...) or empty."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.vpc_cidr_ipv4 == "" || can(cidrhost(var.devai_grant_db_bootstrap.vpc_cidr_ipv4, 0))
    error_message = "vpc_cidr_ipv4 must be an IPv4 CIDR or empty. It allows DNS egress to the VPC resolver only."
  }
  validation {
    condition     = alltrue([for id in var.devai_grant_db_bootstrap.subnet_ids : can(regex("^subnet-[0-9a-f]{8}([0-9a-f]{9})?$", id))])
    error_message = "subnet_ids must be subnet IDs (subnet-...). Use the existing public subnets that have an internet gateway route."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.db_security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.devai_grant_db_bootstrap.db_security_group_id))
    error_message = "db_security_group_id must be a security group ID (sg-...) or empty."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.devai_grant_db_bootstrap.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.db_port >= 1 && var.devai_grant_db_bootstrap.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.db_name == "" || can(regex("^[A-Za-z_][A-Za-z0-9_]{0,62}$", var.devai_grant_db_bootstrap.db_name))
    error_message = "db_name must be a plain identifier (no credentials or query string)."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.execution_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", coalesce(var.devai_grant_db_bootstrap.execution_permissions_boundary_arn, "arn:aws:iam::000000000000:policy/x")))
    error_message = "execution_permissions_boundary_arn must be an IAM policy ARN or null."
  }
  validation {
    condition     = var.devai_grant_db_bootstrap.task_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", coalesce(var.devai_grant_db_bootstrap.task_permissions_boundary_arn, "arn:aws:iam::000000000000:policy/x")))
    error_message = "task_permissions_boundary_arn must be an IAM policy ARN or null."
  }
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.devai_grant_db_bootstrap.log_retention_days)
    error_message = "log_retention_days must be a short CloudWatch retention value: 1, 3, 5, 7, 14 or 30."
  }
}

locals {
  devai_grant_enabled     = var.devai_grant_db_bootstrap_enabled ? 1 : 0
  devai_grant_secret_name = "ranikun/dev/devai-grant/db-cli"
  devai_grant_family      = "dev-devai-grant-db-bootstrap"
  devai_grant_db_user     = "dev_ai_grant_cli"
  devai_grant_inputs_ready = (
    var.devai_grant_db_bootstrap.admin_secret_arn != "" &&
    var.devai_grant_db_bootstrap.vpc_id != "" &&
    var.devai_grant_db_bootstrap.vpc_cidr_ipv4 != "" &&
    length(var.devai_grant_db_bootstrap.subnet_ids) > 0 &&
    var.devai_grant_db_bootstrap.db_security_group_id != "" &&
    var.devai_grant_db_bootstrap.db_host != "" &&
    var.devai_grant_db_bootstrap.db_name != ""
  )
  devai_grant_ca_url = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"

  # Heredoc note: HCL does not unescape heredoc text, so \getenv below is written with ONE backslash (psql meta-command).
  # Privilege functions that need a specific relkind are guarded by CASE: PostgreSQL may evaluate WHERE quals in any order
  # (real PG16 run: has_sequence_privilege was reached for a TOAST table without the guard).
  # I5 effective-privilege facts, shared by the admin transaction (before COMMIT) and the login check (as the role).
  # Read-only catalog checks. Every finding RAISEs (psql exits 3). There is NO notice-only finding path (R3 B100-R2-M03).
  # Allowed set: CONNECT on the target database, USAGE on schema identity, SELECT on identity.platform_accounts,
  # UPDATE on its 5 columns. Scope: direct and PUBLIC-derived grants (has_*_privilege), column SELECT/INSERT/UPDATE/REFERENCES,
  # functions the role can really run (EXECUTE and USAGE on the schema; trigger functions cannot be called directly and are
  # skipped, e.g. Identity Flyway V3 bump_credential_revision_on_password_change), SECURITY DEFINER (strict, triggers included),
  # owned objects, TEMP, CREATE.
  # System schemas (pg_catalog, information_schema, pg_*) are excluded. Schema public USAGE is the PG15+ default and grants
  # nothing by itself; every object reachable through it is checked. PUBLIC grants are never changed here.
  devai_grant_facts_sql = <<-SQL
    DO $f$
    DECLARE
      r oid := (SELECT oid FROM pg_roles WHERE rolname = 'dev_ai_grant_cli');
      db text := current_database();
      v text;
    BEGIN
      IF r IS NULL THEN RAISE EXCEPTION 'FAIL role dev_ai_grant_cli missing'; END IF;
      IF EXISTS (SELECT 1 FROM pg_roles WHERE oid = r AND (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls OR rolinherit OR NOT rolcanlogin)) THEN
        RAISE EXCEPTION 'FAIL role attributes differ (want LOGIN NOSUPERUSER NOCREATEROLE NOCREATEDB NOREPLICATION NOBYPASSRLS NOINHERIT)'; END IF;
      IF EXISTS (SELECT 1 FROM pg_auth_members WHERE member = r) THEN RAISE EXCEPTION 'FAIL role membership present'; END IF;
      SELECT string_agg(x, ',') INTO v FROM (
        SELECT 'relation ' || c.oid::regclass::text AS x FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace WHERE c.relowner = r
        UNION ALL SELECT 'schema ' || nspname FROM pg_namespace WHERE nspowner = r
        UNION ALL SELECT 'function ' || p.oid::regprocedure::text FROM pg_proc p WHERE p.proowner = r
        UNION ALL SELECT 'type ' || t.oid::regtype::text FROM pg_type t WHERE t.typowner = r AND t.typrelid = 0
        UNION ALL SELECT 'database ' || datname FROM pg_database WHERE datdba = r) o;
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL role owns objects: %', v; END IF;
      IF NOT has_database_privilege(r, db, 'CONNECT') THEN RAISE EXCEPTION 'FAIL CONNECT on database missing'; END IF;
      IF has_database_privilege(r, db, 'CREATE') THEN RAISE EXCEPTION 'FAIL CREATE on database (direct or PUBLIC)'; END IF;
      IF has_database_privilege(r, db, 'TEMP') THEN RAISE EXCEPTION 'FAIL OWNER_GATE TEMP on database (direct or PUBLIC default; not revoked by this task)'; END IF;
      SELECT string_agg(nspname || ':' || pr, ',') INTO v FROM pg_namespace ns CROSS JOIN unnest(ARRAY['USAGE', 'CREATE']) pr
        WHERE nspname NOT IN ('information_schema') AND left(nspname, 3) <> 'pg_' AND has_schema_privilege(r, ns.oid, pr)
          AND NOT (nspname = 'identity' AND pr = 'USAGE') AND NOT (nspname = 'public' AND pr = 'USAGE');
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL schema privilege outside the allowed set: %', v; END IF;
      IF NOT has_schema_privilege(r, 'identity', 'USAGE') THEN RAISE EXCEPTION 'FAIL USAGE on schema identity missing'; END IF;
      SELECT string_agg(c.oid::regclass::text || ':' || pr, ',') INTO v FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
        CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) pr
        WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S') AND ns.nspname <> 'information_schema' AND left(ns.nspname, 3) <> 'pg_'
          AND has_table_privilege(r, c.oid, pr)
          AND NOT (ns.nspname = 'identity' AND c.relname = 'platform_accounts' AND pr = 'SELECT');
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL table privilege outside the allowed set (direct or PUBLIC): %', v; END IF;
      SELECT string_agg(c.oid::regclass::text || ':USAGE', ',') INTO v FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
        WHERE c.relkind = 'S' AND ns.nspname <> 'information_schema' AND left(ns.nspname, 3) <> 'pg_'
          AND CASE WHEN c.relkind = 'S' THEN has_sequence_privilege(r, c.oid, 'USAGE') ELSE false END;
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL sequence USAGE outside the allowed set: %', v; END IF;
      SELECT string_agg(c.oid::regclass::text || '.' || a.attname || ':' || pr, ',') INTO v FROM pg_attribute a
        JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace ns ON ns.oid = c.relnamespace
        CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'REFERENCES']) pr
        WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND ns.nspname <> 'information_schema' AND left(ns.nspname, 3) <> 'pg_'
          AND a.attnum > 0 AND NOT a.attisdropped AND has_column_privilege(r, c.oid, a.attnum, pr)
          AND NOT (ns.nspname = 'identity' AND c.relname = 'platform_accounts' AND pr = 'SELECT')
          AND NOT (ns.nspname = 'identity' AND c.relname = 'platform_accounts' AND pr = 'UPDATE'
                   AND a.attname IN ('status', 'version', 'dev_ai_access', 'primary_email', 'updated_at'));
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL column privilege outside the allowed set (direct or PUBLIC): %', v; END IF;
      SELECT string_agg(a.attname, ',' ORDER BY a.attname) INTO v FROM pg_attribute a
        WHERE a.attrelid = 'identity.platform_accounts'::regclass AND a.attnum > 0 AND NOT a.attisdropped AND has_column_privilege(r, a.attrelid, a.attnum, 'UPDATE');
      IF v IS DISTINCT FROM 'dev_ai_access,primary_email,status,updated_at,version' THEN RAISE EXCEPTION 'FAIL UPDATE columns differ: %', coalesce(v, '(none)'); END IF;
      IF NOT has_table_privilege(r, 'identity.platform_accounts', 'SELECT') THEN RAISE EXCEPTION 'FAIL SELECT on identity.platform_accounts missing'; END IF;
      SELECT string_agg(p.oid::regprocedure::text, ',') INTO v FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
        WHERE ns.nspname <> 'information_schema' AND left(ns.nspname, 3) <> 'pg_' AND p.prosecdef
          AND has_function_privilege(r, p.oid, 'EXECUTE') AND has_schema_privilege(r, ns.oid, 'USAGE');
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL SECURITY DEFINER function executable by the role: %', v; END IF;
      SELECT string_agg(p.oid::regprocedure::text, ',') INTO v FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
        WHERE ns.nspname <> 'information_schema' AND left(ns.nspname, 3) <> 'pg_'
          AND p.prorettype NOT IN ('trigger'::regtype, 'event_trigger'::regtype)
          AND has_function_privilege(r, p.oid, 'EXECUTE') AND has_schema_privilege(r, ns.oid, 'USAGE');
      IF v IS NOT NULL THEN RAISE EXCEPTION 'FAIL function executable by the role (EXECUTE and schema USAGE, direct or PUBLIC): %', v; END IF;
      RAISE NOTICE 'PASS effective privileges = allowed set only (incl. PUBLIC, columns, functions, owned objects, TEMP, CREATE)';
    END
    $f$;
  SQL

  # Container command (RPL-537 R4, invariants I1-I7 in README "불변조건"). Mode comes ONLY from the MODE environment variable
  # (RunTask containerOverrides): create | verify | recover-pending. No inference, no rotation mode. Missing or other -> exit 1.
  #   create          : lock -> role absent AND no labelled secret version -> log-suppression preflight -> PutSecretValue AWSPENDING
  #                     (ClientRequestToken = run id) -> one admin transaction (lock re-check, SET LOCAL log_statement='none',
  #                     CREATE ROLE, grants, I5 facts, COMMIT) -> login check -> promote to AWSCURRENT.
  #   verify          : no write. Exactly one AWSCURRENT, login as the role, I5 facts and behaviour probes (rolled back).
  #   recover-pending : lock -> exactly one AWSPENDING whose password logs in with I5 facts -> promote it.
  # I1 fail-closed: every unknown state prints "FAIL step=<name>" and exits non-zero. There is no warn-and-continue path.
  # I3: only SQLSTATE 28P01 (libpq prints its server message "password authentication failed for user") is an auth failure.
  # I4: one psql coprocess holds pg_try_advisory_lock for the whole run. Each write step first proves that session is alive and
  #     its own backend holds the lock in pg_locks. The DB transaction also re-checks the lock holder pid inside the transaction.
  # Password: \getenv (environment) or PGPASSWORD of the login psql only. Never argv, never logs, never echoed.
  devai_grant_bootstrap_script = <<-SH
    set -eu
    umask 077
    trap '' PIPE
    W=/tmp/grant-work
    LOCK_PID=""
    LOCK_KEY=537537
    step_fail() { echo "FAIL step=$1 $2" >&2; exit 1; }
    cleanup() {
      exec 7>&- 8<&-
      if [ -n "$LOCK_PID" ]; then kill "$LOCK_PID" 2>/dev/null || true; wait "$LOCK_PID" 2>/dev/null || true; fi
      rm -rf "$W" /tmp/rds-ca.pem
    }
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    MODE="$(printenv MODE || true)"
    case "$MODE" in
      create|verify|recover-pending) ;;
      *) step_fail mode "(MODE must be create, verify or recover-pending; nothing changed)" ;;
    esac
    rm -rf "$W" && mkdir -m 700 "$W" || step_fail workdir "(nothing changed)"
    RUN_ID="$(cat /proc/sys/kernel/random/uuid)" || step_fail run-id "(nothing changed)"
    [ -n "$RUN_ID" ] || step_fail run-id "(nothing changed)"
    echo "INFO mode=$MODE run_id=$RUN_ID"
    apk add --no-cache --quiet aws-cli jq || step_fail install-tools "(nothing changed)"
    wget -q -O /tmp/rds-ca.pem "$RDS_CA_URL" || step_fail fetch-rds-ca "(nothing changed)"

    # ---- I7: DescribeSecret JSON parsed with jq. VersionIdsToStages must be an object whose values are arrays.
    JQ_STAGE='(.VersionIdsToStages // {}) | if type != "object" then error("VersionIdsToStages is not an object") else . end
      | to_entries | map(if (.value | type) != "array" then error("stage list is not an array") else . end)
      | map(select(any(.value[]; . == $s)) | .key) | (length | tostring) + " " + join(",")'
    describe_secret() {
      aws secretsmanager describe-secret --secret-id "$GRANT_SECRET_ARN" --output json > "$W/describe.json" 2> "$W/aws.err" \
        || step_fail "describe-secret-$1" "(nothing changed at this step)"
      LABELLED="$(jq -r '(.VersionIdsToStages // {}) | if type != "object" then error("not an object") else length end' "$W/describe.json")" \
        || step_fail "parse-describe-$1" "(nothing changed at this step)"
    }
    # Sets SC_N (count) and SC_IDS (comma list) of versions carrying stage $1 in the last describe_secret output.
    stage_ids() {
      OUT="$(jq -r --arg s "$1" "$JQ_STAGE" "$W/describe.json")" || step_fail "parse-stage-$1" "(nothing changed at this step)"
      SC_N="$(printf '%s' "$OUT" | cut -d' ' -f1)"
      SC_IDS="$(printf '%s' "$OUT" | cut -s -d' ' -f2)"
      case "$SC_N" in ''|*[!0-9]*) step_fail "parse-stage-$1" "(nothing changed at this step)" ;; esac
    }
    # Reads the password of version $1 (stage $2). Exactly one alphanumeric password or FAIL.
    read_version_pw() {
      aws secretsmanager get-secret-value --secret-id "$GRANT_SECRET_ARN" --version-id "$1" --version-stage "$2" --output json > "$W/gsv.json" 2> "$W/aws.err" \
        || step_fail "read-$2-secret" "(nothing changed at this step)"
      STAGE_PW="$(jq -r '.SecretString | fromjson | .password | if type == "string" and test("^[A-Za-z0-9]{32,128}$") then . else error("bad password field") end' "$W/gsv.json")" \
        || step_fail "parse-$2-secret" "(nothing changed at this step)"
      rm -f "$W/gsv.json"
      [ -n "$STAGE_PW" ] || step_fail "parse-$2-secret" "(nothing changed at this step)"
    }

    # ---- I4: single run. psql coprocess on two FIFOs holds a session-level advisory lock for the whole run.
    lock_q() {
      printf '%s\n' "$1" >&7 2>/dev/null || return 1
      IFS= read -r LOCK_ANS <&8 || return 1
      return 0
    }
    lock_open() {
      mkfifo "$W/lock.in" "$W/lock.out" || step_fail lock-open "(nothing changed)"
      psql -X -q -A -t -v ON_ERROR_STOP=1 -v session=lock < "$W/lock.in" > "$W/lock.out" 2> "$W/lock.err" &
      LOCK_PID=$!
      exec 7> "$W/lock.in" 8< "$W/lock.out"
      lock_q "SELECT pg_try_advisory_lock($LOCK_KEY)::text || ':' || pg_backend_pid();" || step_fail lock-connect "(lock session failed; nothing changed)"
      case "$LOCK_ANS" in
        true:*) LOCK_BACKEND="$(printf '%s' "$LOCK_ANS" | cut -d: -f2)" ;;
        false:*) step_fail lock-busy "(another bootstrap run holds the lock; nothing changed)" ;;
        *) step_fail lock-connect "(unexpected lock answer; nothing changed)" ;;
      esac
      case "$LOCK_BACKEND" in ''|*[!0-9]*) step_fail lock-connect "(bad backend pid; nothing changed)" ;; esac
      export LOCK_BACKEND
      echo "PASS step=lock-acquired"
    }
    lock_assert() {
      kill -0 "$LOCK_PID" 2>/dev/null || step_fail "lock-check-before-$1" "(lock session gone; this step not run)"
      lock_q "SELECT pg_backend_pid() || ':' || count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND classid = 0 AND objid = $LOCK_KEY AND objsubid = 1 AND granted;" \
        || step_fail "lock-check-before-$1" "(lock session lost; this step not run)"
      [ "$LOCK_ANS" = "$LOCK_BACKEND:1" ] || step_fail "lock-check-before-$1" "(lock not held by this run; this step not run)"
    }

    # ---- I3: login as the role. Sets LOGIN_RESULT to pass, auth-failed (SQLSTATE 28P01 only) or error.
    login_check() {
      rc=0
      PGPASSWORD="$1" PGUSER=dev_ai_grant_cli psql -X -v ON_ERROR_STOP=1 -v VERBOSITY=verbose 2> "$W/login.err" <<'SQL_VERIFY' || rc=$?
    BEGIN;
    SET LOCAL lock_timeout = '3s';
    ${local.devai_grant_facts_sql}
    DO $v$ DECLARE rid uuid; BEGIN
      SELECT id INTO rid FROM identity.platform_accounts LIMIT 1 FOR UPDATE;
      IF rid IS NOT NULL THEN
        UPDATE identity.platform_accounts SET status = status, version = version, dev_ai_access = dev_ai_access, primary_email = primary_email, updated_at = updated_at WHERE id = rid;
      END IF;
      RAISE NOTICE 'PASS SELECT ... FOR UPDATE and UPDATE of the 5 allowed columns (rows: %, rolled back)', CASE WHEN rid IS NULL THEN 0 ELSE 1 END;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN UPDATE identity.platform_accounts SET created_at = created_at WHERE false; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS UPDATE disallowed column denied'; ELSE RAISE EXCEPTION 'FAIL UPDATE disallowed column was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN DELETE FROM identity.platform_accounts WHERE false; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS DELETE denied'; ELSE RAISE EXCEPTION 'FAIL DELETE was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN INSERT INTO identity.platform_accounts (created_at) SELECT now() WHERE false; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS INSERT denied'; ELSE RAISE EXCEPTION 'FAIL INSERT was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN CREATE TABLE identity.dev_ai_grant_probe (id integer); EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS CREATE TABLE denied'; ELSE RAISE EXCEPTION 'FAIL CREATE TABLE was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN CREATE TEMP TABLE dev_ai_grant_probe_tmp (id integer); EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS CREATE TEMP TABLE denied'; ELSE RAISE EXCEPTION 'FAIL CREATE TEMP TABLE was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN CREATE ROLE dev_ai_grant_probe_role; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS CREATE ROLE denied'; ELSE RAISE EXCEPTION 'FAIL CREATE ROLE was allowed'; END IF;
    END $v$;
    DO $v$ DECLARE ok boolean := false; BEGIN
      BEGIN PERFORM 1 FROM identity.flyway_schema_history LIMIT 0; EXCEPTION WHEN insufficient_privilege OR undefined_table THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS SELECT other identity table denied'; ELSE RAISE EXCEPTION 'FAIL other identity table was readable'; END IF;
    END $v$;
    ROLLBACK;
    SQL_VERIFY
      cat "$W/login.err" >&2
      if [ "$rc" -eq 0 ]; then LOGIN_RESULT=pass
      elif [ "$rc" -eq 2 ] && grep -q 'FATAL:  password authentication failed for user "dev_ai_grant_cli"' "$W/login.err"; then LOGIN_RESULT=auth-failed
      else LOGIN_RESULT=error; fi
      echo "INFO login_result=$LOGIN_RESULT psql_rc=$rc"
    }
    require_login_pass() {
      case "$LOGIN_RESULT" in
        pass) echo "PASS step=$1" ;;
        auth-failed) step_fail "$1" "sqlstate=28P01 (password not accepted; $2)" ;;
        *) step_fail "$1" "(connection or check error, not an auth result; $2)" ;;
      esac
    }

    # ---- I7 promotion. AWSCURRENT must be on 0 or 1 versions; the old one is named in --remove-from-version-id.
    promote_to() {
      describe_secret promote
      stage_ids AWSCURRENT
      REMOVE_FLAG=""
      case "$SC_N" in
        0) ;;
        1) [ "$SC_IDS" != "$1" ] || step_fail promote-awscurrent "(version is already AWSCURRENT; nothing changed)"
           REMOVE_FLAG="--remove-from-version-id $SC_IDS" ;;
        *) step_fail promote-awscurrent "(AWSCURRENT on $SC_N versions; not promoted)" ;;
      esac
      lock_assert promote-awscurrent
      aws secretsmanager update-secret-version-stage --secret-id "$GRANT_SECRET_ARN" --version-stage AWSCURRENT --move-to-version-id "$1" $REMOVE_FLAG > /dev/null 2> "$W/aws.err" \
        || step_fail promote-awscurrent "(DB and AWSPENDING match; rerun MODE=recover-pending)"
      describe_secret after-promote
      stage_ids AWSCURRENT
      [ "$SC_N" = 1 ] && [ "$SC_IDS" = "$1" ] || step_fail after-promote "(AWSCURRENT is not exactly the promoted version)"
      echo "PASS step=promote-awscurrent (value not shown)"
    }

    # ---- main
    case "$MODE" in
    verify)
      describe_secret verify
      stage_ids AWSCURRENT
      [ "$SC_N" = 1 ] || step_fail verify-awscurrent "(AWSCURRENT on $SC_N versions)"
      read_version_pw "$SC_IDS" AWSCURRENT
      login_check "$STAGE_PW"
      require_login_pass verify-login "no write in verify"
      echo "PASS verify: AWSCURRENT login and allowed privileges only; nothing written"
      ;;
    recover-pending)
      lock_open
      describe_secret recover
      stage_ids AWSPENDING
      [ "$SC_N" = 1 ] || step_fail recover-pending "(AWSPENDING on $SC_N versions; nothing changed)"
      PEND_VID="$SC_IDS"
      read_version_pw "$PEND_VID" AWSPENDING
      login_check "$STAGE_PW"
      require_login_pass recover-login "not promoted"
      promote_to "$PEND_VID"
      echo "PASS recovery: AWSPENDING promoted; password not changed"
      ;;
    create)
      lock_open
      lock_q "SELECT count(*) FROM pg_roles WHERE rolname = 'dev_ai_grant_cli';" || step_fail create-precheck-role "(lock session lost; nothing changed)"
      [ "$LOCK_ANS" = 0 ] || step_fail create-precheck-role "(role dev_ai_grant_cli exists; create refuses; nothing changed)"
      describe_secret create
      [ "$LABELLED" = 0 ] || step_fail create-precheck-secret "(secret already has $LABELLED labelled version(s); nothing changed)"
      # I6 preflight before any write: the admin login must be able to suppress statement logging.
      lock_q "BEGIN; SET LOCAL log_statement = 'none'; SET LOCAL log_min_error_statement = 'panic'; SELECT current_setting('log_statement') || ':' || current_setting('log_min_error_statement'); ROLLBACK;" \
        || step_fail log-suppress-preflight "(SET LOCAL log_statement refused; nothing changed)"
      [ "$LOCK_ANS" = "none:panic" ] || step_fail log-suppress-preflight "(log settings not applied; nothing changed)"
      GRANT_PW="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40)" || step_fail generate-password "(nothing changed)"
      [ "$(printf '%s' "$GRANT_PW" | wc -c)" -eq 40 ] || step_fail generate-password "(nothing changed)"
      export GRANT_PW
      printf '{"username":"dev_ai_grant_cli","password":"%s"}' "$GRANT_PW" > "$W/grant-secret.json" || step_fail write-pending-file "(nothing changed)"
      lock_assert put-pending-secret
      PUT_VID="$(aws secretsmanager put-secret-value --secret-id "$GRANT_SECRET_ARN" --secret-string file://$W/grant-secret.json --version-stages AWSPENDING --client-request-token "$RUN_ID" --query VersionId --output text 2> "$W/aws.err")" \
        || step_fail put-pending-secret "(AWSCURRENT unchanged; DB unchanged)"
      rm -f "$W/grant-secret.json"
      [ "$PUT_VID" = "$RUN_ID" ] || step_fail put-pending-secret "(VersionId is not the run id; DB unchanged)"
      echo "PASS step=put-pending-secret (AWSPENDING only)"
      lock_assert db-create-role
      psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=terse -v SHOW_CONTEXT=never <<'SQL_BOOTSTRAP' || step_fail db-create-role "(rolled back; DB unchanged; AWSPENDING left unpromoted, see README)"
    \getenv grant_pw GRANT_PW
    \getenv target_db TARGET_DB
    \getenv lock_backend LOCK_BACKEND
    BEGIN;
    SET LOCAL lock_timeout = '10s';
    SELECT set_config('devai.lock_backend', :'lock_backend', true) AS lock_backend_set \gset
    DO $l$ BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND pid = current_setting('devai.lock_backend')::int
                     AND classid = 0 AND objid = 537537 AND objsubid = 1 AND granted) THEN
        RAISE EXCEPTION 'FAIL bootstrap lock not held by this run';
      END IF;
    END $l$;
    SET LOCAL log_statement = 'none';
    SET LOCAL log_min_error_statement = 'panic';
    DO $l$ BEGIN
      IF current_setting('log_statement') <> 'none' OR current_setting('log_min_error_statement') <> 'panic' THEN
        RAISE EXCEPTION 'FAIL statement logging not suppressed';
      END IF;
    END $l$;
    CREATE ROLE dev_ai_grant_cli WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS PASSWORD :'grant_pw';
    GRANT CONNECT ON DATABASE :"target_db" TO dev_ai_grant_cli;
    GRANT USAGE ON SCHEMA identity TO dev_ai_grant_cli;
    GRANT SELECT ON identity.platform_accounts TO dev_ai_grant_cli;
    GRANT UPDATE (status, version, dev_ai_access, primary_email, updated_at) ON identity.platform_accounts TO dev_ai_grant_cli;
    ${local.devai_grant_facts_sql}
    COMMIT;
    SQL_BOOTSTRAP
      echo "PASS step=db-create-role (committed)"
      login_check "$GRANT_PW"
      require_login_pass verify-login-as-dev_ai_grant_cli "DB role created; AWSCURRENT unchanged; Owner gate"
      promote_to "$RUN_ID"
      echo "PASS complete: create finished"
      ;;
    esac
  SH
}

# The secret itself. No aws_secretsmanager_secret_version: the value is written only by the bootstrap task.
# Default AWS managed key (aws/secretsmanager): no kms_key_id, so no KMS grant is needed anywhere.
# recovery_window_in_days = 0 is a DEV rollback choice: a deleted secret name can be reused at once (see README).
resource "aws_secretsmanager_secret" "devai_grant_db" {
  count                   = local.devai_grant_enabled
  name                    = local.devai_grant_secret_name
  description             = "DevAI grant CLI DB user (dev_ai_grant_cli). Value written only by the one-off bootstrap task; not in Terraform state."
  recovery_window_in_days = 0
  tags                    = merge(var.tags, { Owner = "platform", Purpose = "devai-grant-db-cli" })

  lifecycle {
    precondition {
      condition     = local.devai_grant_inputs_ready
      error_message = "devai_grant_db_bootstrap: admin_secret_arn, vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host and db_name are all required when devai_grant_db_bootstrap_enabled is true."
    }
  }
}

# Dedicated security group for the bootstrap task: no inbound rules. Egress only: 443, DNS to the VPC resolver, DB port.
resource "aws_security_group" "devai_grant_db_bootstrap" {
  count       = local.devai_grant_enabled
  name        = local.devai_grant_family
  description = "DevAI grant DB bootstrap: no inbound; egress 443, DNS and DB port only"
  vpc_id      = var.devai_grant_db_bootstrap.vpc_id
  tags        = merge(var.tags, { Owner = "platform", Purpose = "devai-grant-db-bootstrap" })
}

resource "aws_vpc_security_group_egress_rule" "devai_grant_https" {
  count             = local.devai_grant_enabled
  security_group_id = aws_security_group.devai_grant_db_bootstrap[0].id
  description       = "HTTPS: image pull, apk packages, RDS CA bundle, Secrets Manager API"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "devai_grant_dns_udp" {
  count             = local.devai_grant_enabled
  security_group_id = aws_security_group.devai_grant_db_bootstrap[0].id
  description       = "DNS to VPC resolver (UDP)"
  cidr_ipv4         = var.devai_grant_db_bootstrap.vpc_cidr_ipv4
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "devai_grant_dns_tcp" {
  count             = local.devai_grant_enabled
  security_group_id = aws_security_group.devai_grant_db_bootstrap[0].id
  description       = "DNS to VPC resolver (TCP)"
  cidr_ipv4         = var.devai_grant_db_bootstrap.vpc_cidr_ipv4
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "devai_grant_db" {
  count                        = local.devai_grant_enabled
  security_group_id            = aws_security_group.devai_grant_db_bootstrap[0].id
  description                  = "DB port to the DB security group only"
  referenced_security_group_id = var.devai_grant_db_bootstrap.db_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.devai_grant_db_bootstrap.db_port
  to_port                      = var.devai_grant_db_bootstrap.db_port
}

resource "aws_cloudwatch_log_group" "devai_grant_db_bootstrap" {
  count             = local.devai_grant_enabled
  name              = "/ecs/${local.devai_grant_family}"
  retention_in_days = var.devai_grant_db_bootstrap.log_retention_days
  tags              = merge(var.tags, { Owner = "platform", Purpose = "devai-grant-db-bootstrap" })
}

data "aws_iam_policy_document" "devai_grant_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# Execution role: read the DEV admin secret (ECS injects its username and password keys into this task only), and log writes.
resource "aws_iam_role" "devai_grant_db_bootstrap_execution" {
  count                = local.devai_grant_enabled
  name                 = "${local.devai_grant_family}-execution"
  assume_role_policy   = data.aws_iam_policy_document.devai_grant_assume.json
  permissions_boundary = var.devai_grant_db_bootstrap.execution_permissions_boundary_arn
  tags                 = merge(var.tags, { Owner = "platform", Purpose = "devai-grant-db-bootstrap" })
}

resource "aws_iam_role_policy" "devai_grant_db_bootstrap_execution" {
  count = local.devai_grant_enabled
  name  = "${local.devai_grant_family}-execution"
  role  = aws_iam_role.devai_grant_db_bootstrap_execution[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Exact admin secret ARN (input). Never the grant CLI secret.
        Sid      = "AdminSecretReadForInjection"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [var.devai_grant_db_bootstrap.admin_secret_arn]
      },
      {
        Sid      = "BootstrapLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.devai_grant_db_bootstrap[0].arn}:*"]
      },
    ]
  })
}

# Task role: GetSecretValue (read AWSCURRENT and AWSPENDING to decide no-op, recovery or rotation), PutSecretValue (AWSPENDING only),
# DescribeSecret, and UpdateSecretVersionStage (promote). All on this one secret. The admin secret is never granted here.
resource "aws_iam_role" "devai_grant_db_bootstrap_task" {
  count                = local.devai_grant_enabled
  name                 = "${local.devai_grant_family}-task"
  assume_role_policy   = data.aws_iam_policy_document.devai_grant_assume.json
  permissions_boundary = var.devai_grant_db_bootstrap.task_permissions_boundary_arn
  tags                 = merge(var.tags, { Owner = "platform", Purpose = "devai-grant-db-bootstrap" })
}

resource "aws_iam_role_policy" "devai_grant_db_bootstrap_task" {
  count = local.devai_grant_enabled
  name  = "${local.devai_grant_family}-task"
  role  = aws_iam_role.devai_grant_db_bootstrap_task[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "GrantSecretWriteOnly"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue", "secretsmanager:DescribeSecret", "secretsmanager:UpdateSecretVersionStage"]
        Resource = [aws_secretsmanager_secret.devai_grant_db[0].arn]
      },
    ]
  })
}

resource "aws_ecs_task_definition" "devai_grant_db_bootstrap" {
  count                    = local.devai_grant_enabled
  family                   = local.devai_grant_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.devai_grant_db_bootstrap_execution[0].arn
  task_role_arn            = aws_iam_role.devai_grant_db_bootstrap_task[0].arn
  skip_destroy             = true

  lifecycle {
    precondition {
      condition     = local.devai_grant_inputs_ready
      error_message = "devai_grant_db_bootstrap: admin_secret_arn, vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host and db_name are all required when devai_grant_db_bootstrap_enabled is true."
    }
  }

  container_definitions = jsonencode([{
    name      = "devai-grant-db-bootstrap"
    image     = var.devai_grant_db_bootstrap.image
    essential = true
    command   = ["sh", "-c", local.devai_grant_bootstrap_script]
    environment = [
      { name = "PGHOST", value = var.devai_grant_db_bootstrap.db_host },
      { name = "PGPORT", value = tostring(var.devai_grant_db_bootstrap.db_port) },
      { name = "PGDATABASE", value = var.devai_grant_db_bootstrap.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      { name = "PGCONNECT_TIMEOUT", value = "10" },
      { name = "RDS_CA_URL", value = local.devai_grant_ca_url },
      { name = "TARGET_DB", value = var.devai_grant_db_bootstrap.db_name },
      { name = "GRANT_SECRET_ARN", value = aws_secretsmanager_secret.devai_grant_db[0].arn },
    ]
    # Admin credentials: only here, only in this task. Keys of the existing admin secret, not values.
    secrets = [
      { name = "PGUSER", valueFrom = "${var.devai_grant_db_bootstrap.admin_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${var.devai_grant_db_bootstrap.admin_secret_arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.devai_grant_db_bootstrap[0].name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "bootstrap"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "devai-grant-db-bootstrap" })
}

output "devai_grant_db_bootstrap_task_family" {
  description = "Task definition family for the one-off RunTask of the grant CLI DB bootstrap; null while disabled."
  value       = local.devai_grant_enabled == 1 ? aws_ecs_task_definition.devai_grant_db_bootstrap[0].family : null
}

output "devai_grant_db_secret_arn" {
  description = "ARN of the grant CLI DB secret (value is written only by the bootstrap task). Pass it to environments/dev/platform as devai_grant_db_secret_arn. Null while disabled."
  value       = one(aws_secretsmanager_secret.devai_grant_db[*].arn)
}
