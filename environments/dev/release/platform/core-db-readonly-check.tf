# DEV Core identity DB read-only check (platform-services #94: check before DB apply).
# One-off Fargate task that runs psql as a read-only DB user. It is OFF by default: with the enable flag false,
# every resource and data source below has count 0, so merging this file creates nothing. The task is run by hand
# (RunTask) and has no service, no schedule and no public route. Subnets and the security group are passed at
# RunTask time, not here. The task runs in public subnets with a public IP (the same pattern as the existing services),
# and its dedicated security group has NO inbound rules. Egress is limited to 443, DNS and the DB port.
# The DB user and its secret are created outside this root (Owner Gate, see README). This root references the secret
# by name (data source, read at plan time) and never reads its value into state.

variable "core_db_readonly_check_enabled" {
  type        = bool
  default     = false
  description = "Create the Core DB read-only check task definition, role and log group. false (default) creates nothing."
}

variable "core_db_readonly_check" {
  description = "Inputs for the Core DB read-only check. Required only when core_db_readonly_check_enabled is true. No credentials here; the user and password come from the secret."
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
    db_secret_name                     = optional(string, "")
    expected_db_user                   = optional(string, "")
    db_secret_kms_key_arn              = optional(string, null)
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
    condition     = var.core_db_readonly_check.db_secret_name == "" || can(regex("^[A-Za-z0-9/_+=.@-]{1,512}$", var.core_db_readonly_check.db_secret_name))
    error_message = "db_secret_name must be a Secrets Manager secret name (not an ARN). The value is never read into state."
  }
  validation {
    condition     = var.core_db_readonly_check.db_secret_kms_key_arn == null || can(regex("^arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/[0-9a-f-]{36}$", coalesce(var.core_db_readonly_check.db_secret_kms_key_arn, "x")))
    error_message = "db_secret_kms_key_arn must be a KMS key ARN (key/<uuid>) or null. Set it only when the secret uses a customer-managed key."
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
  core_check_enabled    = var.core_db_readonly_check_enabled ? 1 : 0
  core_check_family     = "dev-core-db-readonly-check"
  core_check_secret_arn = local.core_check_enabled == 1 ? data.aws_secretsmanager_secret.core_db_check[0].arn : ""
  # Preconditions (below) fail the plan when enabled without the inputs. They are not evaluated when disabled.
  core_check_inputs_ready = (
    var.core_db_readonly_check.vpc_id != "" &&
    var.core_db_readonly_check.vpc_cidr_ipv4 != "" &&
    length(var.core_db_readonly_check.subnet_ids) > 0 &&
    var.core_db_readonly_check.db_security_group_id != "" &&
    var.core_db_readonly_check.db_host != "" &&
    var.core_db_readonly_check.db_name != "" &&
    var.core_db_readonly_check.db_secret_name != "" &&
    var.core_db_readonly_check.expected_db_user != ""
  )
  core_check_secret_in_account = local.core_check_secret_arn == "" || startswith(local.core_check_secret_arn, "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:")
  # Fixed regional RDS CA bundle, fetched at task start (no image bake). Region comes from aws_region, not a literal.
  core_check_ca_url = "https://truststore.pki.rds.amazonaws.com/${var.aws_region}/${var.aws_region}-bundle.pem"
  # One psql session, one explicit READ ONLY transaction. The gate DO block runs first; if any check raises, the rest of
  # the statements are skipped, the transaction is rolled back and psql exits non-zero (ON_ERROR_STOP=1). The expected user
  # is a validated identifier embedded as a literal. Checks: session user, privileged attributes, membership in the
  # rds_superuser role, CREATE, ownership of identity objects, direct and column-level write privileges, and any write
  # grant (table or column, PUBLIC included) to a role the session can reach by MEMBER or SET ROLE (inheritance or not).
  core_check_session_sql = "START TRANSACTION READ ONLY; SET LOCAL lock_timeout = '3s'; SET LOCAL statement_timeout = '30s'; DO $gate$ BEGIN IF current_user <> '${var.core_db_readonly_check.expected_db_user}' THEN RAISE EXCEPTION 'gate: session user is not the expected read-only user'; END IF; IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND (rolsuper OR rolcreaterole OR rolcreatedb)) THEN RAISE EXCEPTION 'gate: privileged role attribute'; END IF; IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rds_superuser') AND pg_has_role(current_user, 'rds_superuser'::name, 'MEMBER') THEN RAISE EXCEPTION 'gate: member of rds_superuser'; END IF; IF EXISTS (SELECT 1 FROM pg_namespace n WHERE n.nspname = 'identity' AND (pg_has_role(current_user, n.nspowner, 'MEMBER') OR pg_has_role(current_user, n.nspowner, 'SET'))) THEN RAISE EXCEPTION 'gate: identity schema owner is reachable'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND (pg_has_role(current_user, c.relowner, 'MEMBER') OR pg_has_role(current_user, c.relowner, 'SET'))) THEN RAISE EXCEPTION 'gate: identity table owner is reachable'; END IF; IF has_schema_privilege(current_user, 'identity', 'CREATE') OR has_database_privilege(current_user, current_database(), 'CREATE') THEN RAISE EXCEPTION 'gate: CREATE privilege'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND (has_table_privilege(current_user, c.oid, 'INSERT') OR has_table_privilege(current_user, c.oid, 'UPDATE') OR has_table_privilege(current_user, c.oid, 'DELETE') OR has_table_privilege(current_user, c.oid, 'TRUNCATE') OR has_any_column_privilege(current_user, c.oid, 'INSERT') OR has_any_column_privilege(current_user, c.oid, 'UPDATE'))) THEN RAISE EXCEPTION 'gate: direct write privilege on an identity table or column'; END IF; IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace, LATERAL aclexplode(c.relacl) a WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND a.privilege_type IN ('INSERT','UPDATE','DELETE','TRUNCATE') AND (CASE WHEN a.grantee = 0 THEN true ELSE (pg_has_role(current_user, a.grantee, 'MEMBER') OR pg_has_role(current_user, a.grantee, 'SET')) END)) THEN RAISE EXCEPTION 'gate: reachable role or PUBLIC holds a table write privilege'; END IF; IF EXISTS (SELECT 1 FROM pg_attribute att JOIN pg_class c ON c.oid = att.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace, LATERAL aclexplode(att.attacl) a WHERE n.nspname = 'identity' AND c.relkind IN ('r','p','v','m','f') AND att.attnum > 0 AND NOT att.attisdropped AND a.privilege_type IN ('INSERT','UPDATE') AND (CASE WHEN a.grantee = 0 THEN true ELSE (pg_has_role(current_user, a.grantee, 'MEMBER') OR pg_has_role(current_user, a.grantee, 'SET')) END)) THEN RAISE EXCEPTION 'gate: reachable role or PUBLIC holds a column write privilege'; END IF; END $gate$; SHOW server_version; SHOW lock_timeout; SHOW statement_timeout; SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20; SELECT count(*) AS platform_accounts_count FROM identity.platform_accounts; COMMIT;"
}

# Name lookup only (no value read). Count-gated, so a disabled plan makes no Secrets Manager call.
data "aws_secretsmanager_secret" "core_db_check" {
  count = local.core_check_enabled
  name  = var.core_db_readonly_check.db_secret_name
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
      error_message = "core_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, db_secret_name and expected_db_user are all required when core_db_readonly_check_enabled is true."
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

# Secret: GetSecretValue on the one read-only DB secret only. Logs: its own log group streams only.
# KMS: kms:Decrypt on one customer-managed key, only when db_secret_kms_key_arn is set (null adds no statement).
data "aws_iam_policy_document" "core_check_execution" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.core_check_secret_arn]
  }
  dynamic "statement" {
    for_each = var.core_db_readonly_check.db_secret_kms_key_arn == null ? [] : [var.core_db_readonly_check.db_secret_kms_key_arn]
    content {
      actions   = ["kms:Decrypt"]
      resources = [statement.value]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
      }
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
      error_message = "core_db_readonly_check: vpc_id, vpc_cidr_ipv4, subnet_ids, db_security_group_id, db_host, db_name, db_secret_name and expected_db_user are all required when core_db_readonly_check_enabled is true."
    }
    precondition {
      condition     = local.core_check_secret_in_account
      error_message = "core_db_readonly_check: the secret must be in this DEV account and region."
    }
  }

  container_definitions = jsonencode([{
    name      = "core-db-readonly-check"
    image     = var.core_db_readonly_check.image
    essential = true
    # Order: fetch the RDS CA bundle (fail-closed), then run one psql session (ON_ERROR_STOP=1): READ ONLY transaction,
    # privilege gate first (any violation aborts before the check statements), then the check. verify-full uses the CA.
    # Password: injected by ECS from Secrets Manager into PGPASSWORD. It is not in this task definition, state or logs.
    # Output: versions, checksums, server version, settings and one count. No row values, no PII.
    command = ["sh", "-c", "wget -q -O /tmp/rds-ca.pem \"$RDS_CA_URL\" && psql -X -q -v ON_ERROR_STOP=1 -c \"$SESSION_SQL\""]
    environment = [
      { name = "PGHOST", value = var.core_db_readonly_check.db_host },
      { name = "PGPORT", value = tostring(var.core_db_readonly_check.db_port) },
      { name = "PGDATABASE", value = var.core_db_readonly_check.db_name },
      { name = "PGSSLMODE", value = "verify-full" },
      { name = "PGSSLROOTCERT", value = "/tmp/rds-ca.pem" },
      { name = "PGCONNECT_TIMEOUT", value = "10" },
      { name = "RDS_CA_URL", value = local.core_check_ca_url },
      { name = "SESSION_SQL", value = local.core_check_session_sql },
    ]
    secrets = [
      { name = "PGUSER", valueFrom = "${local.core_check_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${local.core_check_secret_arn}:password::" },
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
