# DEV document hub (RPL-633): one DynamoDB table, and one Lambda with its own role. Its own state key, no change to any other root.
#
# Three switches, all off by default:
#   document_hub_enabled           false: this root creates nothing, whatever the other values are.
#                                  true:  the table and its alarms.
#   document_hub_function_enabled  true (with the first switch): also the role, function, aliases, log group and function alarms.
#   identity_invoke_enabled        true (with the function): the role may call the Identity account check.
#
# The table comes first and stays. Stop the hub with reserved_concurrency = 0 or by turning the function switch off, not with the first
# switch: once the table exists, turning the first switch off fails the plan (prevent_destroy) instead of deleting documents.
# Turning the function switch off also deletes its log group.
#
# Not here, on purpose: public API routes, the invoke permission of any caller (gateway, MCP server; the latter is in the
# platform root), the Identity alias itself (identity-lambda root), and the permissions boundary (release-boundaries root).
#
# Code and alias versions belong to the release tool. First creation still needs lambda_s3_bucket, lambda_s3_key and
# lambda_source_code_hash (base64 SHA-256 of the zip, see variables.tf). Later plans ignore changes to them.
# modules/product-lambda is not used: it always creates an HTTP API and one alias, and its table grant has no delete.

locals {
  table_on    = var.document_hub_enabled ? 1 : 0
  function_on = var.document_hub_enabled && var.document_hub_function_enabled ? 1 : 0

  name      = "dev-platform-document-hub" # table and function; log group name fits the existing /aws/lambda/dev-platform-* pattern
  aliases   = { web = var.web_alias_version, mcp = var.mcp_alias_version }
  table_arn = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${local.name}"
  log_group = "/aws/lambda/${local.name}"
  log_arn   = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"

  # Same keys as the other DEV roots. Service is the cost allocation key.
  tags = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "document-hub"
  }

  # Plain values (jsonencode), so the tests read the exact statements.
  assume_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  # Item actions on this table only. Transactions are authorized by these same item actions. No Scan, batch write, index,
  # table administration or backup action. Account erasure uses a separate role.
  table_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "DocumentHubTableItems"
      Effect = "Allow"
      Action = [
        "dynamodb:BatchGetItem",
        "dynamodb:ConditionCheckItem",
        "dynamodb:DeleteItem",
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:Query",
        "dynamodb:UpdateItem",
      ]
      Resource = [local.table_arn]
    }]
  })

  logs_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "OwnLogGroupOnly"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["${local.log_arn}:*"]
    }]
  })

  # Account check only. The names are fixed in the identity-lambda root and in the boundary.
  identity_invoke_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "IdentityAccountCheckInvoke"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:ranikun-platform-dev-identity:document-hub"]
    }]
  })
}

# ---- Table. AWS-owned key (no server_side_encryption block), no index.
resource "aws_dynamodb_table" "document_hub" {
  count                       = local.table_on
  name                        = local.name
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  range_key                   = "sk"
  deletion_protection_enabled = true
  tags                        = local.tags

  # Cost ceiling. Above it DynamoDB throttles and the app answers 503.
  on_demand_throughput {
    max_read_request_units  = var.max_read_request_units
    max_write_request_units = var.max_write_request_units
  }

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
  # 35 days of backup, stated instead of left to the provider default. The deletion-mark contract (40 days) assumes this window.
  point_in_time_recovery {
    enabled                 = true
    recovery_period_in_days = 35
  }

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = var.max_read_request_units != null && var.max_write_request_units != null
      error_message = "max_read_request_units and max_write_request_units are Owner values with no default. Without them the table has no cost ceiling."
    }
  }
}

# ---- Execution role
resource "aws_iam_role" "document_hub" {
  count                = local.function_on
  name                 = "${local.name}-exec"
  assume_role_policy   = local.assume_policy
  permissions_boundary = var.permissions_boundary_arn
  tags                 = local.tags

  lifecycle {
    precondition {
      condition     = var.permissions_boundary_arn != null
      error_message = "permissions_boundary_arn is required for the function. The boundary is created by the administrator path, never here."
    }
  }
}

resource "aws_iam_role_policy" "table" {
  count  = local.function_on
  name   = "dynamodb-document-hub"
  role   = aws_iam_role.document_hub[0].id
  policy = local.table_policy
}

resource "aws_iam_role_policy" "logs" {
  count  = local.function_on
  name   = "logs"
  role   = aws_iam_role.document_hub[0].id
  policy = local.logs_policy
}

resource "aws_iam_role_policy" "identity_invoke" {
  count  = local.function_on == 1 && var.identity_invoke_enabled ? 1 : 0
  name   = "invoke-identity-account-check"
  role   = aws_iam_role.document_hub[0].id
  policy = local.identity_invoke_policy
}

# ---- Function
resource "aws_cloudwatch_log_group" "document_hub" {
  count             = local.function_on
  name              = local.log_group
  retention_in_days = var.log_retention_days
  tags              = local.tags
}

resource "aws_lambda_function" "document_hub" {
  count                          = local.function_on
  function_name                  = local.name
  role                           = aws_iam_role.document_hub[0].arn
  runtime                        = "java21"
  handler                        = var.lambda_handler
  architectures                  = ["x86_64"]
  memory_size                    = var.lambda_memory_mb
  timeout                        = var.lambda_timeout_seconds
  reserved_concurrent_executions = var.reserved_concurrency
  publish                        = true
  tags                           = local.tags

  s3_bucket        = var.lambda_s3_bucket
  s3_key           = var.lambda_s3_key
  source_code_hash = var.lambda_source_code_hash

  # Off = no block at all. A block with apply_on "None" is a no-op the provider still reports as a change on every plan (RPL-633).
  dynamic "snap_start" {
    for_each = var.snap_start_enabled ? [1] : []
    content {
      apply_on = "PublishedVersions"
    }
  }

  environment {
    variables = var.environment
  }

  lifecycle {
    precondition {
      condition     = var.lambda_handler != null && var.lambda_s3_bucket != null && var.lambda_s3_key != null && var.lambda_source_code_hash != null
      error_message = "The function needs lambda_handler, lambda_s3_bucket, lambda_s3_key and lambda_source_code_hash of a reviewed build."
    }
    precondition {
      condition     = var.reserved_concurrency != null
      error_message = "reserved_concurrency is an Owner value with no default. Check the account's unreserved pool first."
    }
    # The web alias answers CORS with this one origin. Missing, empty or another value would leave the web routes without CORS.
    # Checked here, not in a variable validation, because the switch is document_hub_function_enabled (another variable).
    precondition {
      condition     = try(var.environment["PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS"], "") == "https://devai.ranikunlabs.com"
      error_message = "With the function on, PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS must be exactly the approved https origin. The value is not shown."
    }

    # Code belongs to the release tool (scripts/dev-lambda-release in platform-infra's release path), not to this root.
    # Without this, the next plan after a release would point the function back at the code in the variables.
    # Environment, role, and reserved concurrency stay managed here.
    # A change to environment or memory here publishes a new version (publish = true), but no alias moves to it:
    # the release tool moves web and mcp together at the next release. To stop the hub at once, set reserved_concurrency = 0.
    ignore_changes = [s3_bucket, s3_key, source_code_hash]
  }

  depends_on = [
    aws_cloudwatch_log_group.document_hub,
    aws_dynamodb_table.document_hub,
    aws_iam_role_policy.logs,
    aws_iam_role_policy.table,
  ]
}

# The aliases separate callers (browser traffic, MCP server). The release tool moves and rolls back both together, never one alone. Both use the same role, so what the mcp
# alias may do is decided by the application, and who may invoke it by the caller's own policy.
resource "aws_lambda_alias" "document_hub" {
  for_each         = local.function_on == 1 ? local.aliases : {}
  name             = each.key
  function_name    = aws_lambda_function.document_hub[0].function_name
  function_version = coalesce(each.value, aws_lambda_function.document_hub[0].version)

  # The release tool moves web and mcp between published versions. A plan must not move them back.
  # Pinning a version through web_alias_version or mcp_alias_version is not applied after this change; use the release tool's rollback.
  lifecycle {
    ignore_changes = [function_version]
  }
}
