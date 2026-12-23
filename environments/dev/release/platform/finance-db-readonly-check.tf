# DEV Finance DB Flyway history read-only check (RPL-343). Reusable one-off check: edit the expected list and the
# query/gate inputs to check another migration history.
# One-off Fargate task that runs psql as a read-only DB user and prints the Flyway history of one schema with a PASS/FAIL
# verdict per row. It is OFF by default: with the enable flag false, every resource and data source below has count 0, so
# merging this file creates nothing. The task is run by hand (RunTask) and has no service, no schedule and no public
# route. Subnets and the security group are passed at RunTask time, not here. The task runs in public subnets with a
# public IP, and its dedicated security group has NO inbound rules. Egress is limited to 443, DNS and the DB port.
# The DB user and its SSM SecureString parameter are created outside this root (see README). This root only builds the
# parameter ARN from its name. It has no aws_ssm_parameter resource or data source, so no value reaches state.
# IAM policies are jsonencode (not policy documents) so the tests can check every statement offline.

variable "finance_db_readonly_check_enabled" {
  type        = bool
  default     = false
  description = "Create the Finance DB Flyway read-only check task definition, role and log group. false (default) creates nothing."
}

variable "finance_db_readonly_check" {
  description = "Inputs for the Finance DB Flyway read-only check. Required only when finance_db_readonly_check_enabled is true. No credentials here; the password comes from an SSM SecureString parameter referenced by name."
  sensitive   = true
  default     = {}
  type = object({
    # postgres:16-alpine (same digest as the Core check). Resolves to linux/amd64 on X86_64 Fargate.
    image                              = optional(string, "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6")
    db_host                            = optional(string, "")
    vpc_id                             = optional(string, "")
    vpc_cidr_ipv4                      = optional(string, "")
    subnet_ids                         = optional(list(string), [])
    db_security_group_id               = optional(string, "")
    db_port                            = optional(number, 5432)
    db_name                            = optional(string, "")
    schema_name                        = optional(string, "")
    db_password_parameter_name         = optional(string, "")
    expected_db_user                   = optional(string, "")
    execution_permissions_boundary_arn = optional(string, null)
    log_retention_days                 = optional(number, 14)
  })
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.finance_db_readonly_check.image))
    error_message = "image must be a digest-pinned reference (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = var.finance_db_readonly_check.vpc_id == "" || can(regex("^vpc-[0-9a-f]{8}([0-9a-f]{9})?$", var.finance_db_readonly_check.vpc_id))
    error_message = "vpc_id must be a VPC ID (vpc-...) or empty."
  }
  validation {
    condition     = var.finance_db_readonly_check.vpc_cidr_ipv4 == "" || can(cidrhost(var.finance_db_readonly_check.vpc_cidr_ipv4, 0))
    error_message = "vpc_cidr_ipv4 must be an IPv4 CIDR or empty. It allows DNS egress to the VPC resolver only."
  }
  validation {
    condition     = alltrue([for id in var.finance_db_readonly_check.subnet_ids : can(regex("^subnet-[0-9a-f]{8}([0-9a-f]{9})?$", id))])
    error_message = "subnet_ids must be subnet IDs (subnet-...). Use the existing public subnets that have an internet gateway route."
  }
  validation {
    condition     = var.finance_db_readonly_check.db_security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.finance_db_readonly_check.db_security_group_id))
    error_message = "db_security_group_id must be a security group ID (sg-...) or empty."
  }
  validation {
    condition     = var.finance_db_readonly_check.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.finance_db_readonly_check.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.finance_db_readonly_check.db_port >= 1 && var.finance_db_readonly_check.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.finance_db_readonly_check.db_name == "" || can(regex("^[A-Za-z_][A-Za-z0-9_]{0,62}$", var.finance_db_readonly_check.db_name))
    error_message = "db_name must be a plain identifier (no credentials or query string)."
  }
  validation {
    condition     = var.finance_db_readonly_check.schema_name == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.finance_db_readonly_check.schema_name))
    error_message = "schema_name must be a plain lowercase identifier. It is embedded in the SQL as an identifier, so no quotes or dots."
  }
  validation {
    condition     = var.finance_db_readonly_check.expected_db_user == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.finance_db_readonly_check.expected_db_user))
    error_message = "expected_db_user must be a plain role name (the dedicated read-only DB user). The gate fails if the session user differs."
  }
  validation {
    condition     = var.finance_db_readonly_check.db_password_parameter_name == "" || can(regex("^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", var.finance_db_readonly_check.db_password_parameter_name))
    error_message = "db_password_parameter_name must be an SSM parameter name starting with / (not an ARN). The value is never read into state."
  }
  validation {
    condition     = var.finance_db_readonly_check.execution_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", coalesce(var.finance_db_readonly_check.execution_permissions_boundary_arn, "arn:aws:iam::000000000000:policy/x")))
    error_message = "execution_permissions_boundary_arn must be an IAM policy ARN or null."
  }
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.finance_db_readonly_check.log_retention_days)
    error_message = "log_retention_days must be a short CloudWatch retention value: 1, 3, 5, 7, 14 or 30."
  }
}

locals {
  finance_check_enabled = var.finance_db_readonly_check_enabled ? 1 : 0
  finance_check_family  = "dev-finance-db-readonly-check"
  # Built from the name only (no data source). Parameter names start with "/", so the ARN joins "parameter" and the name.
  finance_check_password_param_arn = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${var.finance_db_readonly_check.db_password_parameter_name}"
  finance_check_log_group_name     = "/ecs/${local.finance_check_family}"
  # Preconditions (below) fail the plan when enabled without the inputs. They are not evaluated when disabled.
  finance_check_inputs_ready = (
    var.finance_db_readonly_check.vpc_id != "" &&
    var.finance_db_readonly_check.vpc_cidr_ipv4 != "" &&
    length(var.finance_db_readonly_check.subnet_ids) > 0 &&
    var.finance_db_readonly_check.db_security_group_id != "" &&
    var.finance_db_readonly_check.db_host != "" &&
    var.finance_db_readonly_check.db_name != "" &&
    var.finance_db_readonly_check.schema_name != "" &&
    var.finance_db_readonly_check.db_password_parameter_name != "" &&
    var.finance_db_readonly_check.expected_db_user != ""
  )
  # Expected Flyway history (V1..V5, all success=true). Edit this list to check another migration set.
  finance_expected = [
    { version = "1", checksum = 1099700561 },
    { version = "2", checksum = -1888573139 },
    { version = "3", checksum = -2035693257 },
    { version = "4", checksum = 364885604 },
    { version = "5", checksum = 882677658 },
  ]
  finance_expected_values = join(", ", [for e in local.finance_expected : "('${e.version}', ${e.checksum})"])
  # Fixed regional RDS CA bundle, fetched at task start (no image bake). Region comes from aws_region, not a literal.
  finance_check_ca_url = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  # One psql session, one explicit READ ONLY transaction. The gate DO block runs first; if any check raises, the rest is
  # skipped, the transaction is rolled back and psql exits non-zero (ON_ERROR_STOP=1). The schema and expected user are
  # validated identifiers embedded as literals. Gate: session user, privileged attributes, zero role memberships, USAGE on
  # the schema and SELECT on flyway_schema_history (both required), no ownership, no CREATE, no write privilege on any
  # table or column of the schema (PUBLIC grants are included by has_*_privilege).
  # Query: one SELECT on flyway_schema_history ordered by installed_rank. Each row gets PASS only when its version is in
  # the expected list with the same checksum and success=true, and the history has exactly the expected number of rows
  # with distinct versions. Any other row, or a missing expected version, gives FAIL.
  # Exception: when Flyway creates the schema itself it writes one row first (type SCHEMA, rank 0, no version, no
  # checksum). That exact row is printed as SCHEMA and not counted, so a correct database is not reported as FAIL.
  # Every other row without a version still gives FAIL. tests/finance-db-gate-repro.sh runs these cases for real.
  finance_check_session_sql = "START TRANSACTION READ ONLY; SET LOCAL lock_timeout = '3s'; SET LOCAL statement_timeout = '30s'; DO $gate$ BEGIN IF current_user <> '${var.finance_db_readonly_check.expected_db_user}' THEN RAISE EXCEPTION 'gate: session user is not the expected read-only user'; END IF; IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND (rolsuper OR rolcreaterole OR rolcreatedb)) THEN RAISE EXCEPTION 'gate: privileged role attribute'; END IF; IF EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.member = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user has role membership'; END IF; IF NOT has_schema_privilege(current_user, '${var.finance_db_readonly_check.schema_name}', 'USAGE') OR NOT has_table_privilege(current_user, '${var.finance_db_readonly_check.schema_name}.flyway_schema_history', 'SELECT') THEN RAISE EXCEPTION 'gate: USAGE on the schema and SELECT on flyway_schema_history are required'; END IF; IF EXISTS (SELECT 1 FROM pg_namespace n WHERE n.nspname = '${var.finance_db_readonly_check.schema_name}' AND n.nspowner = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user owns the schema'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = '${var.finance_db_readonly_check.schema_name}' AND c.relkind IN ('r','p','v','m','f') AND c.relowner = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user owns a table in the schema'; END IF; IF has_schema_privilege(current_user, '${var.finance_db_readonly_check.schema_name}', 'CREATE') OR has_database_privilege(current_user, current_database(), 'CREATE') THEN RAISE EXCEPTION 'gate: CREATE privilege'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = '${var.finance_db_readonly_check.schema_name}' AND c.relkind IN ('r','p','v','m','f') AND (has_table_privilege(current_user, c.oid, 'INSERT') OR has_table_privilege(current_user, c.oid, 'UPDATE') OR has_table_privilege(current_user, c.oid, 'DELETE') OR has_table_privilege(current_user, c.oid, 'TRUNCATE') OR has_any_column_privilege(current_user, c.oid, 'INSERT') OR has_any_column_privilege(current_user, c.oid, 'UPDATE'))) THEN RAISE EXCEPTION 'gate: direct write privilege on a table or column in the schema'; END IF; END $gate$; WITH expected(version, checksum) AS (VALUES ${local.finance_expected_values}), history AS (SELECT installed_rank, version, checksum, success, (type = 'SCHEMA' AND installed_rank = 0 AND version IS NULL AND checksum IS NULL AND success) AS schema_row FROM ${var.finance_db_readonly_check.schema_name}.flyway_schema_history), hist AS (SELECT * FROM history WHERE NOT schema_row) SELECT h.installed_rank, h.version, h.checksum, h.success, CASE WHEN h.schema_row THEN 'SCHEMA' WHEN e.version IS NOT NULL AND h.checksum = e.checksum AND h.success AND (SELECT count(*) FROM hist) = ${length(local.finance_expected)} AND (SELECT count(DISTINCT version) FROM hist) = ${length(local.finance_expected)} THEN 'PASS' ELSE 'FAIL' END AS result FROM history h LEFT JOIN expected e ON e.version = h.version ORDER BY h.installed_rank; COMMIT;"
}

# Dedicated security group: no inbound rules at all (no ingress block and no ingress rule resource).
# Egress only: 443 to any IPv4 (Docker Hub pull, RDS CA download), DNS (53) to the VPC resolver, and the DB port to the
# DB security group. No NAT, no VPC endpoint. The DB side must allow this group: that rule is owned by the shared root
# (database_ingress_security_group_ids), not added here.
resource "aws_security_group" "finance_db_check" {
  count       = local.finance_check_enabled
  name        = local.finance_check_family
  description = "Finance DB Flyway read-only check: no inbound; egress 443, DNS and DB port only"
  vpc_id      = var.finance_db_readonly_check.vpc_id
  tags        = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })

  lifecycle {
    precondition {
      condition     = local.finance_check_inputs_ready
      error_message = "finance_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, schema_name, db_password_parameter_name and expected_db_user are all required when finance_db_readonly_check_enabled is true."
    }
  }
}

resource "aws_vpc_security_group_egress_rule" "finance_check_https" {
  count             = local.finance_check_enabled
  security_group_id = aws_security_group.finance_db_check[0].id
  description       = "HTTPS: image pull and RDS CA bundle"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "finance_check_dns_udp" {
  count             = local.finance_check_enabled
  security_group_id = aws_security_group.finance_db_check[0].id
  description       = "DNS to VPC resolver (UDP)"
  cidr_ipv4         = var.finance_db_readonly_check.vpc_cidr_ipv4
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "finance_check_dns_tcp" {
  count             = local.finance_check_enabled
  security_group_id = aws_security_group.finance_db_check[0].id
  description       = "DNS to VPC resolver (TCP)"
  cidr_ipv4         = var.finance_db_readonly_check.vpc_cidr_ipv4
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "finance_check_db" {
  count                        = local.finance_check_enabled
  security_group_id            = aws_security_group.finance_db_check[0].id
  description                  = "Finance DB port to the DB security group only"
  referenced_security_group_id = var.finance_db_readonly_check.db_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.finance_db_readonly_check.db_port
  to_port                      = var.finance_db_readonly_check.db_port
}

resource "aws_cloudwatch_log_group" "finance_db_check" {
  count             = local.finance_check_enabled
  name              = local.finance_check_log_group_name
  retention_in_days = var.finance_db_readonly_check.log_retention_days
  tags              = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })
}

# Execution role only. No task role: psql calls no AWS API. The image is a public registry image pulled anonymously,
# so no ECR statement is needed. An optional permissions boundary is passed in as input (none is reused from
# release-boundaries: no existing boundary fits a DB-check execution role).
resource "aws_iam_role" "finance_db_check_execution" {
  count = local.finance_check_enabled
  name  = "${local.finance_check_family}-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  permissions_boundary = var.finance_db_readonly_check.execution_permissions_boundary_arn
  tags                 = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })
}

# Exactly three statements: read the one SecureString parameter, decrypt it only through SSM in this region, and write
# only to this task's own log group. Built from names, so the tests can check every statement offline.
resource "aws_iam_role_policy" "finance_db_check_execution" {
  count = local.finance_check_enabled
  role  = aws_iam_role.finance_db_check_execution[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadPasswordParameter"
        Effect   = "Allow"
        Action   = ["ssm:GetParameters"]
        Resource = [local.finance_check_password_param_arn]
      },
      {
        Sid      = "DecryptPasswordViaSsm"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
        Condition = {
          StringEquals = { "kms:ViaService" = "ssm.${var.aws_region}.amazonaws.com" }
        }
      },
      {
        Sid      = "WriteOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.finance_check_log_group_name}:*"]
      },
    ]
  })
}

resource "aws_ecs_task_definition" "finance_db_check" {
  count                    = local.finance_check_enabled
  family                   = local.finance_check_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.finance_db_check_execution[0].arn
  skip_destroy             = true

  lifecycle {
    precondition {
      condition     = local.finance_check_inputs_ready
      error_message = "finance_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, schema_name, db_password_parameter_name and expected_db_user are all required when finance_db_readonly_check_enabled is true."
    }
  }

  container_definitions = jsonencode([{
    name      = "finance-db-readonly-check"
    image     = var.finance_db_readonly_check.image
    essential = true
    # First line: TARGET host, db, schema and user, so the log shows which database was checked. Never the password.
    # Order: fetch the RDS CA bundle (fail-closed), then one psql session (ON_ERROR_STOP=1) with the READ ONLY transaction
    # and the gate. Output goes to a file first so the verdict is computed from the rows: VERDICT=PASS only when psql exits 0,
    # all rows are PASS and the PASS count equals the expected count. Otherwise VERDICT=FAIL and the task exits 1.
    # Password: injected by ECS from SSM Parameter Store into PGPASSWORD. It is not in this task definition, state or logs.
    # Output: Flyway version, checksum, success and PASS/FAIL per row. No other data, no PII.
    command = ["sh", "-c", "echo \"TARGET host=$PGHOST db=$PGDATABASE schema=$TARGET_SCHEMA user=$PGUSER\"; wget -q -O /tmp/rds-ca.pem \"$RDS_CA_URL\" && psql -X -q -A -t -F '|' -v ON_ERROR_STOP=1 -c \"$SESSION_SQL\" > /tmp/flyway-check.out; rc=$?; cat /tmp/flyway-check.out; pass=$(grep -c '|PASS$' /tmp/flyway-check.out); fail=$(grep -c '|FAIL$' /tmp/flyway-check.out); if [ $rc -eq 0 ] && [ \"$pass\" = \"${length(local.finance_expected)}\" ] && [ \"$fail\" = 0 ]; then echo 'VERDICT=PASS'; else echo 'VERDICT=FAIL'; exit 1; fi"]
    environment = [
      { name = "PGHOST", value = var.finance_db_readonly_check.db_host },
      { name = "PGUSER", value = var.finance_db_readonly_check.expected_db_user },
      { name = "PGPORT", value = tostring(var.finance_db_readonly_check.db_port) },
      { name = "PGDATABASE", value = var.finance_db_readonly_check.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      # The DEV Aurora cluster pauses when idle and takes about 15s to wake up (RPL-437). One long wait, no retry loop.
      { name = "PGCONNECT_TIMEOUT", value = "60" },
      # Only for the TARGET line. libpq does not read it.
      { name = "TARGET_SCHEMA", value = var.finance_db_readonly_check.schema_name },
      { name = "RDS_CA_URL", value = local.finance_check_ca_url },
      { name = "SESSION_SQL", value = local.finance_check_session_sql },
    ]
    secrets = [
      { name = "PGPASSWORD", valueFrom = local.finance_check_password_param_arn },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.finance_db_check[0].name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "psql"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "db-readonly-check" })
}

output "finance_db_readonly_check_task_family" {
  description = "Task definition family for the manual RunTask of the Finance DB Flyway read-only check; null while disabled."
  value       = local.finance_check_enabled == 1 ? aws_ecs_task_definition.finance_db_check[0].family : null
}

output "finance_db_readonly_check_security_group_id" {
  description = "Security group for the RunTask of the Finance DB Flyway read-only check (no inbound). The DB side must allow it on the DB port via the shared root. Null while disabled."
  value       = local.finance_check_enabled == 1 ? aws_security_group.finance_db_check[0].id : null
}
