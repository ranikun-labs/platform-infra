# DEV wake Lambda: the Worker calls it when the upstream is unavailable, and it sets desiredCount=1 for the
# gateway, core and one product service. No ALB. Nothing is created while ecs_wake_enabled is false.
#
# Auth: HMAC-SHA256 over "<X-Wake-Timestamp>.<raw body>" with the key set out-of-band. The key lives in Secrets Manager
# (default) or, with hmac_secret_source = "ssm", in one SSM SecureString at /ranikun/dev/ecs-wake/hmac. Only the
# selected store is read; a failed read rejects the request, never falls back.
# Skew window 60 seconds. The function URL is auth NONE by design, so the HMAC check is the only gate; reserved
# concurrency 2 caps abuse and cost.
#
# Permissions: ecs:DescribeServices and ecs:UpdateService on exactly four service ARNs, log writes to the one log
# group, and one key read: GetSecretValue on the one secret (secretsmanager), or GetParameter on the one parameter
# plus kms:Decrypt on the SSM key scoped by ViaService and encryption context (ssm). Only one key read is granted.
# An exact dev-boundary policy ARN is optional (DEV lean setup: null attaches none). A boundary must also allow
# ssm:GetParameter and kms:Decrypt when the ssm source is used (see README).

locals {
  on   = var.ecs_wake_enabled ? 1 : 0
  name = "ranikun-platform-dev-ecs-wake"

  # Allow-list lives in code, not in variables, so changing it is a reviewed diff.
  always  = { gateway = "ranikun-platform-dev-gateway", core = "ranikun-platform-dev-core" }
  targets = { carelog = "ranikun-carelog-dev-api", finance = "ranikun-finance-dev-api" }

  service_arns = [
    for n in concat(values(local.always), values(local.targets)) :
    "${replace(var.cluster_arn, ":cluster/", ":service/")}/${n}"
  ]

  secret_name = "ranikun/dev/ecs-wake/hmac"
  log_group   = "/aws/lambda/${local.name}"
  log_arn     = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"

  # SSM source (RPL-636). One fixed name, not a variable: a changed name is a reviewed diff. Terraform never
  # creates or reads the value; the Owner writes it out-of-band as a SecureString.
  use_ssm           = var.hmac_secret_source == "ssm"
  ssm_parameter     = "/ranikun/dev/ecs-wake/hmac"
  ssm_parameter_arn = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.ssm_parameter}"
}

data "archive_file" "wake" {
  count       = local.on
  type        = "zip"
  source_file = "${path.module}/handler/wake.py"
  output_path = "${path.module}/.terraform/wake-handler.zip"
}

resource "aws_secretsmanager_secret" "wake" {
  count                   = local.on
  name                    = local.secret_name
  description             = "HMAC key for the DEV wake Lambda. Value is set out-of-band by the Owner; never in Terraform state."
  recovery_window_in_days = 7
}

resource "aws_cloudwatch_log_group" "wake" {
  count             = local.on
  name              = local.log_group
  retention_in_days = 30
}

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "wake" {
  count                = local.on
  name                 = "${local.name}-lambda"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "wake" {
  count = local.on

  statement {
    sid       = "LogsOwnGroupOnly"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_arn}:*"]
  }
  statement {
    sid       = "DescribeWakeServices"
    actions   = ["ecs:DescribeServices"]
    resources = local.service_arns
  }
  # ecs:UpdateService is scoped by resource ARN only. No IAM condition key exists for desiredCount, so the
  # handler's allow-list (WAKE_ALWAYS / WAKE_TARGETS) is the only limit on the value it sets (always 1).
  statement {
    sid       = "StartWakeServices"
    actions   = ["ecs:UpdateService"]
    resources = local.service_arns
  }
  # Exactly one key store per deploy. Default (secretsmanager) keeps this statement; ssm drops it.
  dynamic "statement" {
    for_each = local.use_ssm ? [] : [1]
    content {
      sid       = "ReadHmacSecretOnly"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = [one(aws_secretsmanager_secret.wake[*].arn)]
    }
  }
  # ssm: GetParameter on the one exact parameter ARN. WithDecryption needs kms:Decrypt on the key that
  # encrypts the SecureString (aws/ssm by default). The key ARN is not known here (no alias lookup, so no
  # plan-time KMS read), so the grant uses key/* and is limited by ViaService=ssm and the encryption context
  # PARAMETER_ARN = this parameter only. This matches the product-lambda precedent (PR 158).
  dynamic "statement" {
    for_each = local.use_ssm ? [1] : []
    content {
      sid       = "ReadWakeSsmParameterOnly"
      actions   = ["ssm:GetParameter"]
      resources = [local.ssm_parameter_arn]
    }
  }
  dynamic "statement" {
    for_each = local.use_ssm ? [1] : []
    content {
      sid       = "DecryptWakeSsmKeyViaSsm"
      actions   = ["kms:Decrypt"]
      resources = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["ssm.${var.aws_region}.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "kms:EncryptionContext:PARAMETER_ARN"
        values   = [local.ssm_parameter_arn]
      }
    }
  }
}

resource "aws_iam_role_policy" "wake" {
  count  = local.on
  name   = "${local.name}-lambda"
  role   = one(aws_iam_role.wake[*].id)
  policy = one(data.aws_iam_policy_document.wake[*].json)
}

resource "aws_lambda_function" "wake" {
  count                          = local.on
  function_name                  = local.name
  role                           = one(aws_iam_role.wake[*].arn)
  runtime                        = "python3.12"
  handler                        = "wake.handler"
  filename                       = one(data.archive_file.wake[*].output_path)
  source_code_hash               = one(data.archive_file.wake[*].output_base64sha256)
  timeout                        = 10
  memory_size                    = 128
  reserved_concurrent_executions = 2

  # Default env is unchanged except that the handler code changed. The SSM keys appear only with the ssm switch,
  # and WAKE_SECRET_ID is dropped then, so the handler has one store to read.
  environment {
    variables = merge({
      WAKE_CLUSTER = "dev-shared"
      WAKE_ALWAYS  = jsonencode(values(local.always))
      WAKE_TARGETS = jsonencode(local.targets)
      }, local.use_ssm ? {
      WAKE_HMAC_SOURCE        = "ssm"
      WAKE_SSM_PARAMETER_NAME = local.ssm_parameter
      } : {
      WAKE_SECRET_ID = local.secret_name
    })
  }

  depends_on = [aws_iam_role_policy.wake, aws_cloudwatch_log_group.wake]
}

resource "aws_lambda_function_url" "wake" {
  count              = local.on
  function_name      = one(aws_lambda_function.wake[*].function_name)
  authorization_type = "NONE"
}

# Function URLs with auth NONE need this explicit public grant; the HMAC check in the handler is the gate.
#
resource "aws_lambda_permission" "wake_url" {
  count                  = local.on
  statement_id           = "AllowPublicUrlWithHmacGate"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = one(aws_lambda_function.wake[*].function_name)
  principal              = "*"
  function_url_auth_type = "NONE"
}

# New function URLs also need lambda:InvokeFunction, but only when invoked through the URL.
# invoked_via_function_url maps to the condition lambda:InvokedViaFunctionUrl = true, so direct
# invoke by API stays denied. Requires aws provider >= 6.28.0 (pinned in versions.tf).
resource "aws_lambda_permission" "wake_invoke" {
  count                    = local.on
  statement_id             = "AllowInvokeViaFunctionUrlOnly"
  action                   = "lambda:InvokeFunction"
  function_name            = one(aws_lambda_function.wake[*].function_name)
  principal                = "*"
  invoked_via_function_url = true
}
