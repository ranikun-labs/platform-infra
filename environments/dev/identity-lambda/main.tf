# DEV Identity Lambda (RPL-446, Draft). Platform Core on Lambda: java21, SnapStart, 1024 MB, Non-VPC.
# Source of requirements: platform-services docs/runbooks/identity-lambda-runner.md (PR 107).
#
# Nothing is created while identity_lambda_enabled is false. Apply, secret values, deploy and DB cutover are Owner gates.
# Reused (not managed here): the account status and handoff tables, the DEV HTTP API, the SES identity, the dev-boundary policy.
# New: the Lambda, its role and per-table policies, log group, two secret shells, optionally the identity table.

locals {
  on   = var.identity_lambda_enabled ? 1 : 0
  name = "ranikun-platform-dev-identity"

  table_arn = { for k, v in {
    account_status = var.account_status_table_name
    handoff        = var.handoff_table_name
    identity       = var.identity_table_name
  } : k => "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${v}" }

  log_group = "/aws/lambda/${local.name}"
  log_arn   = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"

  alias_name = "live"

  environment = merge(var.extra_environment, {
    PLATFORM_ENVIRONMENT                                = "dev"
    PLATFORM_IDENTITY_ACCOUNT_STATUS_REGION             = var.aws_region
    PLATFORM_IDENTITY_ACCOUNT_STATUS_TABLE              = var.account_status_table_name
    PLATFORM_IDENTITY_HANDOFF_TABLE                     = var.handoff_table_name
    PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS = tostring(var.account_status_clock_skew_seconds)
  })

  secret_arns = concat(
    aws_secretsmanager_secret.devai_signing[*].arn,
    aws_secretsmanager_secret.upstash[*].arn,
  )
}

# ---- Secrets: shells only. Values are injected by the Owner out-of-band; never in Terraform state or code.
resource "aws_secretsmanager_secret" "devai_signing" {
  count                   = local.on
  name                    = "ranikun/dev/identity/devai-signing-key"
  description             = "Dev AI JWT signing key, separate from every other signing key. Value set out-of-band by the Owner."
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret" "upstash" {
  count                   = var.identity_lambda_enabled && var.create_upstash_secret ? 1 : 0
  name                    = "ranikun/dev/identity/upstash"
  description             = "Upstash connection secret. Value set out-of-band by the Owner."
  recovery_window_in_days = 7
}

resource "aws_cloudwatch_log_group" "identity" {
  count             = local.on
  name              = local.log_group
  retention_in_days = var.log_retention_days
}

# ---- New identity table (optional). PITR and deletion protection on; on-demand billing, no always-on capacity.
resource "aws_dynamodb_table" "identity" {
  # Independent of identity_lambda_enabled: switching the Lambda off must never plan a destroy of this table.
  count                       = var.create_identity_table ? 1 : 0
  name                        = var.identity_table_name
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  range_key                   = "sk"
  deletion_protection_enabled = true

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
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
  lifecycle {
    prevent_destroy = true
  }
}

# ---- Execution role
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "identity" {
  count                = local.on
  name                 = "${local.name}-exec"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.permissions_boundary_arn
}

# One inline policy per concern. No Query, Scan, Delete, wildcard resource, kms:Sign or IAM action anywhere.
data "aws_iam_policy_document" "logs" {
  statement {
    sid       = "LogsOwnGroupOnly"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_arn}:*"]
  }
}

data "aws_iam_policy_document" "account_status" {
  statement {
    sid       = "AccountStatusTableItemAccess"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
    resources = [local.table_arn.account_status]
  }
}

data "aws_iam_policy_document" "handoff" {
  statement {
    sid       = "HandoffTableWriteOnly"
    actions   = ["dynamodb:PutItem"]
    resources = [local.table_arn.handoff]
  }
}

data "aws_iam_policy_document" "identity_table" {
  statement {
    sid       = "IdentityTableItemAccess"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"]
    resources = [local.table_arn.identity]
  }
}

data "aws_iam_policy_document" "secrets" {
  statement {
    sid       = "ReadIdentitySecretsOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = length(local.secret_arns) > 0 ? local.secret_arns : ["arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/identity/none"]
  }
}

data "aws_iam_policy_document" "ses" {
  statement {
    sid       = "SendFromApprovedAddressOnly"
    actions   = ["ses:SendEmail", "ses:SendRawEmail"]
    resources = [coalesce(var.ses_identity_arn, "arn:aws:ses:${var.aws_region}:${var.aws_account_id}:identity/unset")]
    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [coalesce(var.ses_from_address, "unset@invalid")]
    }
  }
}

resource "aws_iam_role_policy" "logs" {
  count  = local.on
  name   = "logs"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.logs.json
}

resource "aws_iam_role_policy" "account_status" {
  count  = local.on
  name   = "dynamodb-account-status"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.account_status.json
}

resource "aws_iam_role_policy" "handoff" {
  count  = local.on
  name   = "dynamodb-handoff"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.handoff.json
}

resource "aws_iam_role_policy" "identity_table" {
  count  = var.identity_lambda_enabled && var.create_identity_table ? 1 : 0
  name   = "dynamodb-identity"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.identity_table.json
}

resource "aws_iam_role_policy" "secrets" {
  count  = local.on
  name   = "secrets-read"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.secrets.json
}

resource "aws_iam_role_policy" "ses" {
  count  = var.identity_lambda_enabled && var.ses_identity_arn != null ? 1 : 0
  name   = "ses-send"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.ses.json
}

# ---- Function. SnapStart applies to published versions only, so API traffic goes through the alias.
resource "aws_lambda_function" "identity" {
  count                          = local.on
  function_name                  = local.name
  role                           = one(aws_iam_role.identity[*].arn)
  runtime                        = "java21"
  handler                        = "com.ranikunlabs.platform.core.lambda.StreamLambdaHandler::handleRequest"
  architectures                  = ["x86_64"]
  memory_size                    = var.lambda_memory_mb
  timeout                        = var.lambda_timeout_seconds
  reserved_concurrent_executions = var.lambda_reserved_concurrency
  publish                        = true

  filename         = var.lambda_filename
  s3_bucket        = var.lambda_s3_bucket
  s3_key           = var.lambda_s3_key
  source_code_hash = var.lambda_source_code_hash

  snap_start {
    apply_on = "PublishedVersions"
  }

  environment {
    variables = local.environment
  }

  # No vpc_config: Non-VPC by design (no NAT, no ENI cold start).

  lifecycle {
    precondition {
      condition     = (var.lambda_filename != null) != (var.lambda_s3_bucket != null && var.lambda_s3_key != null)
      error_message = "Set exactly one artifact source: lambda_filename, or lambda_s3_bucket with lambda_s3_key."
    }
    precondition {
      condition     = var.lambda_source_code_hash != null
      error_message = "lambda_source_code_hash is required so a new artifact publishes a new version."
    }
    precondition {
      condition     = var.account_status_clock_skew_seconds != null
      error_message = "account_status_clock_skew_seconds is an Owner decision with no default; the app fails at startup without it."
    }
    precondition {
      condition     = var.api_id != null
      error_message = "api_id (the existing DEV HTTP API) is required when enabled."
    }
    precondition {
      condition     = var.ses_identity_arn == null || var.ses_from_address != null
      error_message = "ses_from_address is required when ses_identity_arn is set."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.identity,
    aws_iam_role_policy.logs,
    aws_iam_role_policy.account_status,
    aws_iam_role_policy.handoff,
    aws_iam_role_policy.secrets,
  ]
}

resource "aws_lambda_alias" "live" {
  count            = local.on
  name             = local.alias_name
  function_name    = one(aws_lambda_function.identity[*].function_name)
  function_version = one(aws_lambda_function.identity[*].version)
}

# ---- API Gateway: new integration and routes on the existing HTTP API. Payload 1.0 matches the AwsProxyRequest handler.
resource "aws_apigatewayv2_integration" "identity" {
  count                  = local.on
  api_id                 = var.api_id
  integration_type       = "AWS_PROXY"
  integration_method     = "POST"
  integration_uri        = one(aws_lambda_alias.live[*].invoke_arn)
  payload_format_version = "1.0"
  timeout_milliseconds   = 30000
}

resource "aws_apigatewayv2_route" "identity" {
  for_each  = var.identity_lambda_enabled ? toset(var.api_route_keys) : toset([])
  api_id    = var.api_id
  route_key = each.value
  target    = "integrations/${one(aws_apigatewayv2_integration.identity[*].id)}"
}

resource "aws_lambda_permission" "api" {
  count         = local.on
  statement_id  = "AllowDevHttpApiInvokeAlias"
  action        = "lambda:InvokeFunction"
  function_name = one(aws_lambda_function.identity[*].function_name)
  qualifier     = one(aws_lambda_alias.live[*].name)
  principal     = "apigateway.amazonaws.com"
  source_arn    = "arn:aws:execute-api:${var.aws_region}:${var.aws_account_id}:${var.api_id}/*/*/api/v1/auth/dev-ai/*"
}
