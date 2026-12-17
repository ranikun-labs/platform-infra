# DEV DevAI Grant CLI DB user bootstrap (RPL-537). Owner approved: one least-privilege Aurora role for the grant CLI
# (dev_ai_grant_cli), its own Secrets Manager secret, and a one-off Fargate task that creates the role and writes its password.
# OFF by default (devai_grant_db_bootstrap_enabled = false): no secret, role, task definition, log group or security group is planned.
# Grants (the only ones): CONNECT on the DEV database, USAGE on schema identity, SELECT on identity.platform_accounts,
# UPDATE on five of its columns (status, version, dev_ai_access, primary_email, updated_at). No DELETE, INSERT, DDL, other
# schemas, other tables or admin privilege. Basis: platform-services #100 (HEAD 431ac05) SELECT ... FOR UPDATE + UPDATE of those columns.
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
  # Container command. Order (Owner-review contract, RPL-537 R1):
  #   (a) generate the password in the container
  #   (b) PutSecretValue with stage AWSPENDING only (AWSCURRENT unchanged)
  #   (c) one psql transaction: ALTER ROLE PASSWORD, exact grants, catalog facts. COMMIT only if every check passes
  #   (c2) login verify as dev_ai_grant_cli with the pending password (behavioral probes). Needs (c) committed
  #   (d) move AWSCURRENT to the pending version (UpdateSecretVersionStage)
  # Failure before (c) COMMIT: DB password unchanged (rolled back), AWSCURRENT unchanged. Rerun is safe.
  # Failure at (c2): the DB password IS changed (committed), AWSCURRENT still the old value. Rerun repeats (a)-(d) and is safe.
  # Failure at (d): DB and AWSPENDING match, AWSCURRENT still old. Rerun is safe.
  # Each failure prints one line "FAIL step=<name>" to stderr. Password: \getenv (environment) only, never argv or logs.
  # HCL heredoc: escapes are NOT processed, so the psql meta-command is written with ONE backslash.
  devai_grant_bootstrap_script = <<-SH
    set -eu
    umask 077
    trap 'rm -f /tmp/grant-secret.json' EXIT
    apk add --no-cache --quiet aws-cli || { echo "FAIL step=install-aws-cli" >&2; exit 1; }
    wget -q -O /tmp/rds-ca.pem "$RDS_CA_URL" || { echo "FAIL step=fetch-rds-ca" >&2; exit 1; }
    GRANT_PW="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40)" || { echo "FAIL step=generate-password" >&2; exit 1; }
    export GRANT_PW
    echo "PASS step=generate-password"
    printf '{"username":"dev_ai_grant_cli","password":"%s"}' "$GRANT_PW" > /tmp/grant-secret.json || { echo "FAIL step=write-pending-file" >&2; exit 1; }
    PENDING_VID="$(aws secretsmanager put-secret-value --secret-id "$GRANT_SECRET_ARN" --secret-string file:///tmp/grant-secret.json --version-stages AWSPENDING --client-request-token "$(cat /proc/sys/kernel/random/uuid)" --query VersionId --output text)" || { echo "FAIL step=put-pending-secret" >&2; exit 1; }
    echo "PASS step=put-pending-secret (AWSPENDING only, AWSCURRENT unchanged)"
    psql -X -q -v ON_ERROR_STOP=1 <<'SQL_BOOTSTRAP' || { echo "FAIL step=db-alter-grant-and-catalog-facts (rolled back, DB password unchanged)" >&2; exit 1; }
    \getenv grant_pw GRANT_PW
    \getenv target_db TARGET_DB
    BEGIN;
    DO $b$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dev_ai_grant_cli') THEN
        CREATE ROLE dev_ai_grant_cli;
      END IF;
    END
    $b$;
    ALTER ROLE dev_ai_grant_cli WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS PASSWORD :'grant_pw';
    REVOKE ALL ON ALL TABLES IN SCHEMA identity FROM dev_ai_grant_cli;
    REVOKE ALL ON SCHEMA identity FROM dev_ai_grant_cli;
    GRANT CONNECT ON DATABASE :"target_db" TO dev_ai_grant_cli;
    GRANT USAGE ON SCHEMA identity TO dev_ai_grant_cli;
    GRANT SELECT ON identity.platform_accounts TO dev_ai_grant_cli;
    GRANT UPDATE (status, version, dev_ai_access, primary_email, updated_at) ON identity.platform_accounts TO dev_ai_grant_cli;
    DO $f$
    DECLARE
      r oid := (SELECT oid FROM pg_roles WHERE rolname = 'dev_ai_grant_cli');
      db text := current_database();
      v text;
      mc integer;
    BEGIN
      SELECT coalesce(string_agg(a.attname || ':' || p.privilege_type, ',' ORDER BY a.attname, p.privilege_type), '') INTO v
        FROM pg_attribute a CROSS JOIN LATERAL aclexplode(a.attacl) p
        WHERE a.attrelid = 'identity.platform_accounts'::regclass AND a.attnum > 0 AND p.grantee = r;
      IF v = 'dev_ai_access:UPDATE,primary_email:UPDATE,status:UPDATE,updated_at:UPDATE,version:UPDATE' THEN RAISE NOTICE 'PASS column privileges = exactly UPDATE on the 5 allowed columns';
      ELSE RAISE EXCEPTION 'FAIL column privilege drift'; END IF;
      SELECT coalesce(string_agg(n.nspname || '.' || c.relname || ':' || p.privilege_type, ',' ORDER BY n.nspname, c.relname, p.privilege_type), '') INTO v
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace CROSS JOIN LATERAL aclexplode(c.relacl) p WHERE p.grantee = r;
      IF v = 'identity.platform_accounts:SELECT' THEN RAISE NOTICE 'PASS table privileges = exactly SELECT on identity.platform_accounts';
      ELSE RAISE EXCEPTION 'FAIL table privilege drift'; END IF;
      SELECT coalesce(string_agg(n.nspname || ':' || p.privilege_type, ',' ORDER BY n.nspname, p.privilege_type), '') INTO v
        FROM pg_namespace n CROSS JOIN LATERAL aclexplode(n.nspacl) p WHERE p.grantee = r;
      IF v = 'identity:USAGE' THEN RAISE NOTICE 'PASS schema privileges = exactly USAGE on identity';
      ELSE RAISE EXCEPTION 'FAIL schema privilege drift'; END IF;
      SELECT coalesce(string_agg(p.privilege_type, ',' ORDER BY p.privilege_type), '') INTO v
        FROM pg_database d CROSS JOIN LATERAL aclexplode(d.datacl) p WHERE d.datname = db AND p.grantee = r;
      IF v = 'CONNECT' THEN RAISE NOTICE 'PASS database privileges = exactly CONNECT';
      ELSE RAISE EXCEPTION 'FAIL database privilege drift'; END IF;
      SELECT count(*) INTO mc FROM pg_auth_members WHERE member = r;
      IF mc = 0 THEN RAISE NOTICE 'PASS role memberships = 0';
      ELSE RAISE EXCEPTION 'FAIL role membership present'; END IF;
      IF has_database_privilege('dev_ai_grant_cli', db, 'CREATE') THEN RAISE EXCEPTION 'FAIL role has database CREATE';
      ELSE RAISE NOTICE 'PASS role database CREATE = false'; END IF;
      IF has_schema_privilege('dev_ai_grant_cli', 'identity', 'CREATE') THEN RAISE EXCEPTION 'FAIL role has CREATE on identity';
      ELSE RAISE NOTICE 'PASS role CREATE on identity = false'; END IF;
      IF has_schema_privilege('dev_ai_grant_cli', 'public', 'CREATE') THEN RAISE NOTICE 'FINDING CREATE on schema public reachable (PUBLIC grant, not revoked here: global change out of scope)';
      ELSE RAISE NOTICE 'PASS CREATE on schema public = false (role and PUBLIC)'; END IF;
      IF has_database_privilege('dev_ai_grant_cli', db, 'TEMP') THEN RAISE NOTICE 'FINDING TEMP on database reachable (PUBLIC default, not revoked here)';
      ELSE RAISE NOTICE 'PASS TEMP on database = false'; END IF;
    END
    $f$;
    COMMIT;
    SQL_BOOTSTRAP
    echo "PASS step=db-alter-grant-and-catalog-facts (committed)"
    PGPASSWORD="$GRANT_PW" PGUSER=dev_ai_grant_cli psql -X -v ON_ERROR_STOP=1 <<'SQL_VERIFY' || { echo "FAIL step=verify-login-as-dev_ai_grant_cli (DB password already changed; AWSCURRENT unchanged; rerun is safe)" >&2; exit 1; }
    BEGIN;
    DO $v$ BEGIN PERFORM 1 FROM identity.platform_accounts LIMIT 0; RAISE NOTICE 'PASS login SELECT identity.platform_accounts'; END $v$;
    DO $v$ BEGIN UPDATE identity.platform_accounts SET updated_at = updated_at WHERE false; RAISE NOTICE 'PASS UPDATE allowed column (rolled back)'; END $v$;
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
      BEGIN PERFORM 1 FROM identity.flyway_schema_history LIMIT 0; EXCEPTION WHEN insufficient_privilege THEN ok := true; END;
      IF ok THEN RAISE NOTICE 'PASS SELECT other identity table denied'; ELSE RAISE EXCEPTION 'FAIL other identity table was readable'; END IF;
    END $v$;
    DO $v$ DECLARE n text; cnt integer := 0; BEGIN
      FOR n IN SELECT nspname FROM pg_namespace WHERE nspname NOT IN ('identity', 'public', 'information_schema') AND left(nspname, 3) <> 'pg_' LOOP
        IF has_schema_privilege(current_user, n, 'USAGE') OR has_schema_privilege(current_user, n, 'CREATE') THEN cnt := cnt + 1; END IF;
      END LOOP;
      IF cnt = 0 THEN RAISE NOTICE 'PASS other product schemas: no USAGE or CREATE'; ELSE RAISE EXCEPTION 'FAIL other product schema privilege (count %)', cnt; END IF;
    END $v$;
    ROLLBACK;
    SQL_VERIFY
    echo "PASS step=verify-login-as-dev_ai_grant_cli"
    aws secretsmanager update-secret-version-stage --secret-id "$GRANT_SECRET_ARN" --version-stage AWSCURRENT --move-to-version-id "$PENDING_VID" > /dev/null || { echo "FAIL step=promote-awscurrent (DB and AWSPENDING match; rerun is safe)" >&2; exit 1; }
    echo "PASS step=promote-awscurrent (value not shown)"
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

# Task role: PutSecretValue (AWSPENDING), DescribeSecret, and UpdateSecretVersionStage (move AWSCURRENT). One secret only.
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
        Action   = ["secretsmanager:PutSecretValue", "secretsmanager:DescribeSecret", "secretsmanager:UpdateSecretVersionStage"]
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
