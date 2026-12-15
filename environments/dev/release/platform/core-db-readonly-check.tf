# DEV Core identity DB read-only check (platform-services #94: check before DB apply).
# One-off Fargate task that runs psql as a read-only DB user. It is OFF by default: with the enable flag false,
# every resource below has count 0, so merging this file creates nothing. The task is run by hand (RunTask) and
# has no service, no schedule and no public route. Subnets and the security group are passed at RunTask time,
# not here (private subnets, assignPublicIp=DISABLED, existing DB security group rules reused, no new ingress).
# The DB user and its secret are created outside this root (Owner Gate, see README). This root only references the
# secret ARN and never reads its value into state.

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
    image              = optional(string, "")
    db_host            = optional(string, "")
    db_port            = optional(number, 5432)
    db_name            = optional(string, "")
    db_secret_arn      = optional(string, "")
    log_retention_days = optional(number, 14)
  })
  validation {
    condition     = var.core_db_readonly_check.image == "" || can(regex("^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$", var.core_db_readonly_check.image))
    error_message = "image must be a digest-pinned reference (name@sha256:<64 hex>) or empty. Tags are not accepted."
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
    condition     = var.core_db_readonly_check.db_secret_arn == "" || can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+$", var.core_db_readonly_check.db_secret_arn))
    error_message = "db_secret_arn must be a Secrets Manager secret ARN or empty. The ARN is a reference only; the value is never read here."
  }
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.core_db_readonly_check.log_retention_days)
    error_message = "log_retention_days must be a short CloudWatch retention value: 1, 3, 5, 7, 14 or 30."
  }
}

locals {
  core_check_enabled = var.core_db_readonly_check_enabled ? 1 : 0
  core_check_family  = "dev-core-db-readonly-check"
  # Preconditions (below) fail the plan when enabled without the inputs. They are not evaluated when disabled.
  core_check_inputs_ready = (
    var.core_db_readonly_check.image != "" &&
    var.core_db_readonly_check.db_host != "" &&
    var.core_db_readonly_check.db_name != "" &&
    var.core_db_readonly_check.db_secret_arn != ""
  )
  core_check_secret_in_account = var.core_db_readonly_check.db_secret_arn == "" || startswith(var.core_db_readonly_check.db_secret_arn, "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:")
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
# anonymously, so no ECR statement is needed. If it is mirrored to a private ECR later, add a repo-scoped pull statement
# in a separate reviewed change.
resource "aws_iam_role" "core_db_check_execution" {
  count              = local.core_check_enabled
  name               = "${local.core_check_family}-execution"
  assume_role_policy = data.aws_iam_policy_document.core_check_assume.json
  tags               = merge(var.tags, { Owner = "platform", Purpose = "db-readonly-check" })
}

# Secret: GetSecretValue on the one read-only DB secret only. Logs: its own log group streams only.
# KMS: if the secret uses a customer-managed key, kms:Decrypt on that key is also required. UNKNOWN here (not verified).
data "aws_iam_policy_document" "core_check_execution" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.core_db_readonly_check.db_secret_arn]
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
      error_message = "core_db_readonly_check: image, db_host, db_name and db_secret_arn are all required when core_db_readonly_check_enabled is true."
    }
    precondition {
      condition     = local.core_check_secret_in_account
      error_message = "core_db_readonly_check: db_secret_arn must be in this DEV account and region."
    }
  }

  container_definitions = jsonencode([{
    name      = "core-db-readonly-check"
    image     = var.core_db_readonly_check.image
    essential = true
    # Read-only session: default_transaction_read_only blocks writes. Timeouts bound the check. Output has
    # versions, checksums, server version, settings and one count only. No row values, no PII.
    command = [
      "psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c",
      "SET default_transaction_read_only = on; SET lock_timeout = '3s'; SET statement_timeout = '30s'; SHOW server_version; SHOW lock_timeout; SHOW statement_timeout; SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20; SELECT count(*) AS platform_accounts_count FROM identity.platform_accounts;",
    ]
    environment = [
      { name = "PGHOST", value = var.core_db_readonly_check.db_host },
      { name = "PGPORT", value = tostring(var.core_db_readonly_check.db_port) },
      { name = "PGDATABASE", value = var.core_db_readonly_check.db_name },
      # require = TLS without CA verification (public image has no RDS CA bundle). See README known limit.
      { name = "PGSSLMODE", value = "require" },
      { name = "PGCONNECT_TIMEOUT", value = "10" },
    ]
    secrets = [
      { name = "PGUSER", valueFrom = "${var.core_db_readonly_check.db_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${var.core_db_readonly_check.db_secret_arn}:password::" },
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
