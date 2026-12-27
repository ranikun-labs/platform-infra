# DEV Core identity DB read-only check (platform-services #94: check before DB apply).
# One-off Fargate task that runs psql as a read-only DB user. It is OFF by default: with the enable flag false,
# every resource and data source below has count 0, so merging this file creates nothing. The task is run by hand
# (RunTask) and has no service, no schedule and no public route. Subnets and the security group are passed at
# RunTask time, not here. The task runs in public subnets with a public IP (the same pattern as the existing services),
# and its dedicated security group has NO inbound rules. Egress is limited to 443, DNS and the DB port.
# The DB user and its SSM SecureString parameter are created outside this root (Owner Gate, see README). This root only
# builds the parameter ARN from its name. It has no aws_ssm_parameter resource or data source, so no value reaches state.

variable "core_db_readonly_check_enabled" {
  type        = bool
  default     = false
  description = "Create the Core DB read-only check task definition, role and log group. false (default) creates nothing."
}

variable "core_db_readonly_check_scope" {
  type        = string
  default     = "narrow"
  description = "Queries the check runs. narrow (default): privilege gate, Flyway history and account status counts only. wide: also settings, column/constraint presence, open-transaction and lock catalogs. The privilege gate runs in both."
  validation {
    condition     = contains(["narrow", "wide"], var.core_db_readonly_check_scope)
    error_message = "core_db_readonly_check_scope must be narrow (default) or wide."
  }
}

variable "core_db_readonly_check" {
  description = "Inputs for the Core DB read-only check. Required only when core_db_readonly_check_enabled is true. No credentials here; the password comes from an SSM SecureString parameter referenced by name."
  sensitive   = true
  default     = {}
  type = object({
    # postgres:16-alpine (Aurora dev-shared engine major 16), multi-arch index digest. Resolves to linux/amd64 on X86_64 Fargate.
    image                              = optional(string, "postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6")
    db_host                            = optional(string, "")
    vpc_id                             = optional(string, "")
    vpc_cidr_ipv4                      = optional(string, "")
    subnet_ids                         = optional(list(string), [])
    db_security_group_id               = optional(string, "")
    db_port                            = optional(number, 5432)
    db_name                            = optional(string, "")
    db_password_parameter_name         = optional(string, "")
    expected_db_user                   = optional(string, "")
    execution_permissions_boundary_arn = optional(string, null)
    log_retention_days                 = optional(number, 14)
  })
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.core_db_readonly_check.image))
    error_message = "image must be a digest-pinned reference (name@sha256:<64 hex>). Tags are not accepted."
  }
  validation {
    condition     = var.core_db_readonly_check.vpc_id == "" || can(regex("^vpc-[0-9a-f]{8}([0-9a-f]{9})?$", var.core_db_readonly_check.vpc_id))
    error_message = "vpc_id must be a VPC ID (vpc-...) or empty."
  }
  validation {
    condition     = var.core_db_readonly_check.vpc_cidr_ipv4 == "" || can(cidrhost(var.core_db_readonly_check.vpc_cidr_ipv4, 0))
    error_message = "vpc_cidr_ipv4 must be an IPv4 CIDR or empty. It allows DNS egress to the VPC resolver only."
  }
  validation {
    condition     = alltrue([for id in var.core_db_readonly_check.subnet_ids : can(regex("^subnet-[0-9a-f]{8}([0-9a-f]{9})?$", id))])
    error_message = "subnet_ids must be subnet IDs (subnet-...). Use the existing public subnets that have an internet gateway route."
  }
  validation {
    condition     = var.core_db_readonly_check.db_security_group_id == "" || can(regex("^sg-[0-9a-f]{8}([0-9a-f]{9})?$", var.core_db_readonly_check.db_security_group_id))
    error_message = "db_security_group_id must be a security group ID (sg-...) or empty."
  }
  validation {
    condition     = var.core_db_readonly_check.db_host == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$", var.core_db_readonly_check.db_host))
    error_message = "db_host must be a bare hostname (no scheme, user, password or path)."
  }
  validation {
    condition     = var.core_db_readonly_check.db_port >= 1 && var.core_db_readonly_check.db_port <= 65535
    error_message = "db_port must be between 1 and 65535."
  }
  validation {
    condition     = var.core_db_readonly_check.db_name == "" || can(regex("^[A-Za-z_][A-Za-z0-9_]{0,62}$", var.core_db_readonly_check.db_name))
    error_message = "db_name must be a plain identifier (no credentials or query string)."
  }
  validation {
    condition     = var.core_db_readonly_check.expected_db_user == "" || can(regex("^[a-z_][a-z0-9_]{0,62}$", var.core_db_readonly_check.expected_db_user))
    error_message = "expected_db_user must be a plain role name (the dedicated read-only DB user). The gate fails if the session user differs."
  }
  validation {
    condition     = var.core_db_readonly_check.db_password_parameter_name == "" || can(regex("^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", var.core_db_readonly_check.db_password_parameter_name))
    error_message = "db_password_parameter_name must be an SSM parameter name starting with / (not an ARN). The value is never read into state."
  }
  validation {
    condition     = var.core_db_readonly_check.execution_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", coalesce(var.core_db_readonly_check.execution_permissions_boundary_arn, "arn:aws:iam::000000000000:policy/x")))
    error_message = "execution_permissions_boundary_arn must be an IAM policy ARN or null."
  }
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.core_db_readonly_check.log_retention_days)
    error_message = "log_retention_days must be a short CloudWatch retention value: 1, 3, 5, 7, 14 or 30."
  }
}

locals {
  core_check_enabled = var.core_db_readonly_check_enabled ? 1 : 0
  core_check_family  = "dev-core-db-readonly-check"
  # Built from the name only (no data source). Parameter names start with "/", so the ARN joins "parameter" and the name.
  core_check_password_param_arn = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${var.core_db_readonly_check.db_password_parameter_name}"
  # Preconditions (below) fail the plan when enabled without the inputs. They are not evaluated when disabled.
  core_check_inputs_ready = (
    var.core_db_readonly_check.vpc_id != "" &&
    var.core_db_readonly_check.vpc_cidr_ipv4 != "" &&
    length(var.core_db_readonly_check.subnet_ids) > 0 &&
    var.core_db_readonly_check.db_security_group_id != "" &&
    var.core_db_readonly_check.db_host != "" &&
    var.core_db_readonly_check.db_name != "" &&
    var.core_db_readonly_check.db_password_parameter_name != "" &&
    var.core_db_readonly_check.expected_db_user != ""
  )
  # Fixed regional RDS CA bundle, fetched at task start (no image bake). Region comes from aws_region, not a literal.
  core_check_ca_url = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  # No DB privilege is added for the report: the gate requires ZERO role memberships, so pg_monitor or pg_read_all_stats
  # cannot be granted to this user. Other roles' sessions show masked state; the report prints them as unreadable.
  # One psql session, one explicit READ ONLY transaction. The gate DO block runs first; if any check raises, the rest of
  # the statements are skipped, the transaction is rolled back and psql exits non-zero (ON_ERROR_STOP=1). The expected user
  # is a validated identifier embedded as a literal. Checks: session user, privileged attributes, ZERO role memberships
  # (pg_auth_members: covers rds_superuser and predefined pg_* roles, with or without inheritance or SET), direct ownership
  # of the identity schema or tables (an owner can regrant itself), CREATE, and
  # direct table and column write privileges (PUBLIC grants are included by has_*_privilege).
  # Scope (RPL-548). "narrow" (default): privilege gate + Flyway history + account status counts only.
  # "wide": narrow + settings, column/constraint presence, open-transaction and lock catalogs (pg_stat_activity, pg_locks).
  # The wide SQL is the narrow SQL followed by the extended block, so narrow is always a prefix of wide.
  core_check_sql_gate           = "START TRANSACTION READ ONLY; SET LOCAL lock_timeout = '3s'; SET LOCAL statement_timeout = '30s'; DO $gate$ BEGIN IF current_user <> '${var.core_db_readonly_check.expected_db_user}' THEN RAISE EXCEPTION 'gate: session user is not the expected read-only user'; END IF; IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND (rolsuper OR rolcreaterole OR rolcreatedb)) THEN RAISE EXCEPTION 'gate: privileged role attribute'; END IF; IF EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.member = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user has role membership'; END IF; IF EXISTS (SELECT 1 FROM pg_namespace n WHERE n.nspname = 'identity' AND n.nspowner = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user owns the identity schema'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND c.relowner = (SELECT r.oid FROM pg_roles r WHERE r.rolname = current_user)) THEN RAISE EXCEPTION 'gate: session user owns an identity table'; END IF; IF has_schema_privilege(current_user, 'identity', 'CREATE') OR has_database_privilege(current_user, current_database(), 'CREATE') THEN RAISE EXCEPTION 'gate: CREATE privilege'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND (has_table_privilege(current_user, c.oid, 'INSERT') OR has_table_privilege(current_user, c.oid, 'UPDATE') OR has_table_privilege(current_user, c.oid, 'DELETE') OR has_table_privilege(current_user, c.oid, 'TRUNCATE') OR has_any_column_privilege(current_user, c.oid, 'INSERT') OR has_any_column_privilege(current_user, c.oid, 'UPDATE'))) THEN RAISE EXCEPTION 'gate: direct write privilege on an identity table or column'; END IF; END $gate$; "
  core_check_sql_history        = "SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20; "
  core_check_sql_status         = "SELECT s.ord, s.label, count(a.st) AS count FROM (VALUES (1, 'ACTIVE'), (2, 'INACTIVE'), (3, 'SUSPENDED'), (4, 'WITHDRAWN'), (5, '기타')) AS s(ord, label) LEFT JOIN (SELECT CASE WHEN status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN') THEN status ELSE '기타' END AS st FROM identity.platform_accounts) AS a ON a.st = s.label GROUP BY s.ord, s.label ORDER BY s.ord; "
  core_check_sql_extended       = "SHOW server_version; SHOW lock_timeout; SHOW statement_timeout; SELECT count(*) AS platform_accounts_count FROM identity.platform_accounts; SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relname = 'platform_accounts' AND a.attname = 'version' AND a.attnum > 0 AND NOT a.attisdropped) THEN '있음' ELSE '없음' END AS platform_accounts_version_column, CASE WHEN EXISTS (SELECT 1 FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relname = 'platform_accounts' AND a.attname = 'dev_ai_access' AND a.attnum > 0 AND NOT a.attisdropped) THEN '있음' ELSE '없음' END AS platform_accounts_dev_ai_access_column, CASE WHEN EXISTS (SELECT 1 FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relname = 'platform_accounts' AND k.conname = 'platform_accounts_status_check' AND k.contype = 'c') THEN '있음' ELSE '없음' END AS status_check_constraint, CASE WHEN EXISTS (SELECT 1 FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relname = 'platform_accounts' AND k.conname = 'platform_accounts_status_check' AND k.contype = 'c' AND pg_get_constraintdef(k.oid) LIKE '%WITHDRAWN%') THEN '있음' ELSE '없음' END AS status_check_allows_withdrawn, CASE WHEN EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relname = 'shared_signup' AND c.relkind IN ('r', 'p')) THEN '있음' ELSE '없음' END AS shared_signup_table; SELECT count(*) FILTER (WHERE s.xact_start IS NOT NULL) AS visible_open_transactions, count(*) FILTER (WHERE s.xact_start IS NOT NULL AND now() - s.xact_start > interval '60 seconds') AS visible_open_over_60s, CASE WHEN count(*) FILTER (WHERE s.xact_start IS NOT NULL) > 0 THEN max(EXTRACT(EPOCH FROM (now() - s.xact_start)))::bigint::text WHEN count(*) FILTER (WHERE s.state IS NULL AND s.usename IS NOT NULL) > 0 THEN '확인 불가' ELSE '없음' END AS visible_oldest_open_seconds, count(*) FILTER (WHERE s.state IS NULL AND s.usename IS NOT NULL) AS unreadable_sessions FROM pg_stat_activity s WHERE s.pid IS DISTINCT FROM pg_backend_pid() AND s.datname = current_database(); SELECT s.state, COALESCE(s.wait_event_type, 'none') AS wait_event_type, count(*) AS count FROM pg_stat_activity s WHERE s.pid IS DISTINCT FROM pg_backend_pid() AND s.datname = current_database() AND s.xact_start IS NOT NULL GROUP BY s.state, COALESCE(s.wait_event_type, 'none') ORDER BY 1, 2; SELECT l.mode AS lock_mode, count(*) FILTER (WHERE l.granted) AS held, count(*) FILTER (WHERE NOT l.granted) AS waiting FROM pg_locks l JOIN pg_class c ON c.oid = l.relation JOIN pg_namespace n ON n.oid = c.relnamespace WHERE l.locktype = 'relation' AND n.nspname = 'identity' AND c.relname = 'platform_accounts' AND l.database = (SELECT d.oid FROM pg_database d WHERE d.datname = current_database()) AND l.pid IS DISTINCT FROM pg_backend_pid() GROUP BY l.mode ORDER BY 1; SELECT count(*) AS virtualxid_held_cluster_wide_excl_self FROM pg_locks l WHERE l.locktype = 'virtualxid' AND l.granted AND l.pid IS DISTINCT FROM pg_backend_pid(); "
  core_check_session_sql_narrow = "${local.core_check_sql_gate}${local.core_check_sql_history}${local.core_check_sql_status}COMMIT;"
  core_check_session_sql_wide   = "${local.core_check_sql_gate}${local.core_check_sql_history}${local.core_check_sql_status}${local.core_check_sql_extended}COMMIT;"
  core_check_session_sql        = var.core_db_readonly_check_scope == "wide" ? local.core_check_session_sql_wide : local.core_check_session_sql_narrow
}

# Dedicated security group: no inbound rules at all (no ingress block and no ingress rule resource).
# Egress only: 443 to any IPv4 (Docker Hub pull, RDS CA download), DNS (53) to the VPC resolver, and the DB port to the
# DB security group. No NAT, no VPC endpoint. The DB side must allow this group: that rule is owned by the shared root
# (database_ingress_security_group_ids), not added here.
resource "aws_security_group" "core_db_check" {
  count       = local.core_check_enabled
  name        = local.core_check_family
  description = "Core DB read-only check: no inbound; egress 443, DNS and DB port only"
  vpc_id      = var.core_db_readonly_check.vpc_id
  tags        = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })

  lifecycle {
    precondition {
      condition     = local.core_check_inputs_ready
      error_message = "core_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, db_password_parameter_name and expected_db_user are all required when core_db_readonly_check_enabled is true."
    }
  }
}

resource "aws_vpc_security_group_egress_rule" "core_check_https" {
  count             = local.core_check_enabled
  security_group_id = aws_security_group.core_db_check[0].id
  description       = "HTTPS: image pull and RDS CA bundle"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "core_check_dns_udp" {
  count             = local.core_check_enabled
  security_group_id = aws_security_group.core_db_check[0].id
  description       = "DNS to VPC resolver (UDP)"
  cidr_ipv4         = var.core_db_readonly_check.vpc_cidr_ipv4
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "core_check_dns_tcp" {
  count             = local.core_check_enabled
  security_group_id = aws_security_group.core_db_check[0].id
  description       = "DNS to VPC resolver (TCP)"
  cidr_ipv4         = var.core_db_readonly_check.vpc_cidr_ipv4
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "core_check_db" {
  count                        = local.core_check_enabled
  security_group_id            = aws_security_group.core_db_check[0].id
  description                  = "Core DB port to the DB security group only"
  referenced_security_group_id = var.core_db_readonly_check.db_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.core_db_readonly_check.db_port
  to_port                      = var.core_db_readonly_check.db_port
}

resource "aws_cloudwatch_log_group" "core_db_check" {
  count             = local.core_check_enabled
  name              = "/ecs/${local.core_check_family}"
  retention_in_days = var.core_db_readonly_check.log_retention_days
  tags              = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })
}

data "aws_iam_policy_document" "core_check_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# Execution role only. No task role: psql calls no AWS API. The image is a public registry image pulled
# anonymously, so no ECR statement is needed. An optional permissions boundary is passed in as input (none is reused
# from release-boundaries: no existing boundary fits a DB-check execution role; see README).
resource "aws_iam_role" "core_db_check_execution" {
  count                = local.core_check_enabled
  name                 = "${local.core_check_family}-execution"
  assume_role_policy   = data.aws_iam_policy_document.core_check_assume.json
  permissions_boundary = var.core_db_readonly_check.execution_permissions_boundary_arn
  tags                 = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })
}

# Password parameter: ssm:GetParameters on the one SecureString parameter only. Logs: its own log group streams only.
# KMS: kms:Decrypt for the AWS managed key aws/ssm, only through SSM in this region (the managed key ARN is not known here).
data "aws_iam_policy_document" "core_check_execution" {
  statement {
    actions   = ["ssm:GetParameters"]
    resources = [local.core_check_password_param_arn]
  }
  statement {
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [for arn in aws_cloudwatch_log_group.core_db_check[*].arn : "${arn}:*"]
  }
}

resource "aws_iam_role_policy" "core_db_check_execution" {
  count  = local.core_check_enabled
  role   = aws_iam_role.core_db_check_execution[0].id
  policy = data.aws_iam_policy_document.core_check_execution.json
}

resource "aws_ecs_task_definition" "core_db_check" {
  count                    = local.core_check_enabled
  family                   = local.core_check_family
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.core_db_check_execution[0].arn
  skip_destroy             = true

  lifecycle {
    precondition {
      condition     = local.core_check_inputs_ready
      error_message = "core_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, db_password_parameter_name and expected_db_user are all required when core_db_readonly_check_enabled is true."
    }
  }

  container_definitions = jsonencode([{
    name      = "core-db-readonly-check"
    image     = var.core_db_readonly_check.image
    essential = true
    # Order: fetch the RDS CA bundle (fail-closed), then run one psql session (ON_ERROR_STOP=1): READ ONLY transaction,
    # privilege gate first (any violation aborts before the check statements), then the check. verify-full uses the CA.
    # Password: injected by ECS from SSM Parameter Store into PGPASSWORD. It is not in this task definition, state or logs.
    # Output, narrow (default): Flyway versions, success flags and checksums, and counts by status (allowed V4 values, anything else as 기타).
    # Output, wide adds: server version and settings, presence (있음/없음) of the V4-V6 objects, and session and lock counts.
    # No row values, query text, user names or addresses in either scope.
    command = ["sh", "-c", "wget -q -O /tmp/rds-ca.pem \"$RDS_CA_URL\" && psql -X -q -v ON_ERROR_STOP=1 -c \"$SESSION_SQL\""]
    environment = [
      { name = "PGHOST", value = var.core_db_readonly_check.db_host },
      { name = "PGUSER", value = var.core_db_readonly_check.expected_db_user },
      { name = "PGPORT", value = tostring(var.core_db_readonly_check.db_port) },
      { name = "PGDATABASE", value = var.core_db_readonly_check.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      { name = "PGCONNECT_TIMEOUT", value = "10" },
      { name = "RDS_CA_URL", value = local.core_check_ca_url },
      { name = "SESSION_SQL", value = local.core_check_session_sql },
    ]
    secrets = [
      { name = "PGPASSWORD", valueFrom = local.core_check_password_param_arn },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.core_db_check[0].name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "psql"
      }
    }
  }])
  tags = merge(var.tags, { "ranikun:td-source" = "terraform-baseline", Purpose = "db-readonly-check" })
}

output "core_db_readonly_check_task_family" {
  description = "Task definition family for the manual RunTask of the Core DB read-only check; null while disabled."
  value       = local.core_check_enabled == 1 ? aws_ecs_task_definition.core_db_check[0].family : null
}

output "core_db_readonly_check_security_group_id" {
  description = "Security group for the RunTask of the Core DB read-only check (no inbound). The DB side must allow it on the DB port via the shared root. Null while disabled."
  value       = local.core_check_enabled == 1 ? aws_security_group.core_db_check[0].id : null
}
