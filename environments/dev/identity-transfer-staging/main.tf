# Rehearsal resources for the PostgreSQL to DynamoDB identity transfer (RPL-565). Synthetic data only.
# Administrator local apply of this root only (Owner approval). CI does not apply it.
#
# What this root makes, for one rehearsal number <n> (1 to 4 digits):
#   * dev-identity-stg-<n>-identity          (pk S hash, sk S range, TTL attribute "ttl")
#   * dev-identity-stg-<n>-account-status    (accountId S hash, on-demand ceiling read 100, write 20)
#   * dev-identity-stg-<n>-transfer-run      (pk S hash, sk S range, no TTL: lock and checkpoint records must not expire)
#   * dev-identity-stg-<n>-transfer-load     role: check, recompare, status, load, unlock
#   * dev-identity-stg-<n>-transfer-rollback role: rollback, status, unlock
#
# Off by default. The plan creates nothing unless identity_transfer_staging_enabled = true AND rehearsal_number,
# operator_role_arn and permissions_boundary_arn are all set. Both roles need the boundary; without it nothing is created.
# Names come only from rehearsal_number. There is no name input.
#
# Each role may touch only the three tables of its own number, plus the explicit Deny statements below.
# Run store (transfer-run) keys are limited with dynamodb:LeadingKeys to the tool's own key prefixes.

locals {
  create = (
    var.identity_transfer_staging_enabled &&
    var.rehearsal_number != null &&
    var.operator_role_arn != null &&
    var.permissions_boundary_arn != null
  )

  stem = var.rehearsal_number == null ? "dev-identity-stg-unset" : "dev-identity-stg-${var.rehearsal_number}"

  identity_table_name = "${local.stem}-identity"
  status_table_name   = "${local.stem}-account-status"
  run_table_name      = "${local.stem}-transfer-run"

  identity_arn = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.identity_table_name}"
  status_arn   = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.status_table_name}"
  run_arn      = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.run_table_name}"

  rehearsal_tags = var.rehearsal_number == null ? {} : { Rehearsal = var.rehearsal_number }

  # Key prefixes the transfer tool writes to the run store: CHECKPOINT, LOCK, INDEX and RUN#<run id>.
  run_store_keys = ["CHECKPOINT", "LOCK", "INDEX", "RUN#*"]

  trust_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OperatorAssumeOnly"
      Effect    = "Allow"
      Principal = { AWS = var.operator_role_arn }
      Action    = "sts:AssumeRole"
    }]
  })

  # Explicit Denies, shared by both roles. Operating tables (dev-platform-*) are denied for every DynamoDB action.
  # Any other table, including another rehearsal number, is denied through NotResource.
  deny_statements = [
    {
      Sid      = "DenyOperatingTables"
      Effect   = "Deny"
      Action   = ["dynamodb:*"]
      Resource = ["arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/dev-platform-*"]
    },
    {
      Sid         = "DenyTablesOutsideThisRehearsal"
      Effect      = "Deny"
      Action      = ["dynamodb:*"]
      NotResource = [local.identity_arn, local.status_arn, local.run_arn]
    },
    {
      Sid      = "DenyPermissionChanges"
      Effect   = "Deny"
      Action   = ["iam:*", "sts:AssumeRole", "sts:AssumeRole*"]
      Resource = ["*"]
    },
  ]

  # Run store condition: partition key must be one of the tool's prefixes. Null guard, because an absent key makes ForAllValues true.
  run_keys_condition = {
    "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = local.run_store_keys }
    Null                      = { "dynamodb:LeadingKeys" = "false" }
  }

  load_policy = {
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid      = "DescribeRehearsalTables"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = [local.identity_arn, local.status_arn, local.run_arn]
      },
      {
        Sid      = "IdentityTableLoad"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan"]
        Resource = [local.identity_arn]
      },
      {
        Sid      = "AccountStatusTableLoad"
        Effect   = "Allow"
        Action   = ["dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan"]
        Resource = [local.status_arn]
      },
      {
        Sid       = "RunStoreItems"
        Effect    = "Allow"
        Action    = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]
        Resource  = [local.run_arn]
        Condition = local.run_keys_condition
      },
      {
        # Load and unlock release only the lock record. The checkpoint is never deleted by the load role.
        Sid       = "RunStoreLockRelease"
        Effect    = "Allow"
        Action    = ["dynamodb:DeleteItem"]
        Resource  = [local.run_arn]
        Condition = { "ForAllValues:StringEquals" = { "dynamodb:LeadingKeys" = ["LOCK"] }, Null = { "dynamodb:LeadingKeys" = "false" } }
      },
    ], local.deny_statements)
  }

  rollback_policy = {
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid      = "DescribeRehearsalTables"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = [local.identity_arn, local.status_arn, local.run_arn]
      },
      {
        Sid      = "IdentityTableRollback"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]
        Resource = [local.identity_arn]
      },
      {
        Sid      = "AccountStatusTableRollback"
        Effect   = "Allow"
        Action   = ["dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:Scan"]
        Resource = [local.status_arn]
      },
      {
        Sid       = "RunStoreItems"
        Effect    = "Allow"
        Action    = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]
        Resource  = [local.run_arn]
        Condition = local.run_keys_condition
      },
      {
        # Rollback clears the checkpoint after a complete rollback, and releases the lock.
        Sid       = "RunStoreLockAndCheckpointRelease"
        Effect    = "Allow"
        Action    = ["dynamodb:DeleteItem"]
        Resource  = [local.run_arn]
        Condition = { "ForAllValues:StringEquals" = { "dynamodb:LeadingKeys" = ["LOCK", "CHECKPOINT"] }, Null = { "dynamodb:LeadingKeys" = "false" } }
      },
    ], local.deny_statements)
  }
}

resource "aws_dynamodb_table" "identity" {
  count        = local.create ? 1 : 0
  name         = local.identity_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  # Rehearsal data is synthetic and the table is removed after the rehearsal. Protection and PITR are off on purpose.
  deletion_protection_enabled = false

  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
  point_in_time_recovery {
    enabled = false
  }
  server_side_encryption {
    enabled = true
  }

  tags = merge(var.tags, local.rehearsal_tags)
}

resource "aws_dynamodb_table" "account_status" {
  count        = local.create ? 1 : 0
  name         = local.status_table_name
  billing_mode = "PAY_PER_REQUEST"
  on_demand_throughput {
    max_read_request_units  = 100
    max_write_request_units = 20
  }
  hash_key = "accountId"

  deletion_protection_enabled = false

  attribute {
    name = "accountId"
    type = "S"
  }
  point_in_time_recovery {
    enabled = false
  }

  tags = merge(var.tags, local.rehearsal_tags)
}

resource "aws_dynamodb_table" "transfer_run" {
  count        = local.create ? 1 : 0
  name         = local.run_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  # No TTL: lock and checkpoint records must not expire on their own.
  deletion_protection_enabled = false

  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
  point_in_time_recovery {
    enabled = false
  }

  tags = merge(var.tags, local.rehearsal_tags)
}

resource "aws_iam_role" "load" {
  count                = local.create ? 1 : 0
  name                 = "${local.stem}-transfer-load"
  assume_role_policy   = local.trust_policy
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary_arn
  tags                 = merge(var.tags, local.rehearsal_tags)
}

resource "aws_iam_role_policy" "load" {
  count  = local.create ? 1 : 0
  name   = "transfer-load"
  role   = aws_iam_role.load[0].id
  policy = jsonencode(local.load_policy)
}

resource "aws_iam_role" "rollback" {
  count                = local.create ? 1 : 0
  name                 = "${local.stem}-transfer-rollback"
  assume_role_policy   = local.trust_policy
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary_arn
  tags                 = merge(var.tags, local.rehearsal_tags)
}

resource "aws_iam_role_policy" "rollback" {
  count  = local.create ? 1 : 0
  name   = "transfer-rollback"
  role   = aws_iam_role.rollback[0].id
  policy = jsonencode(local.rollback_policy)
}
