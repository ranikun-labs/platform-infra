# DEV wake Lambda: the Worker calls it when the upstream is unavailable, and it sets desiredCount=1 for the
# gateway, core and one product service. No ALB. Nothing is created while ecs_wake_enabled is false.
#
# Auth: HMAC-SHA256 over "<X-Wake-Timestamp>.<raw body>" with the secret in Secrets Manager (value set out-of-band).
# Skew window 60 seconds. The function URL is auth NONE by design, so the HMAC check is the only gate; reserved
# concurrency 2 caps abuse and cost.
#
# Permissions: ecs:DescribeServices and ecs:UpdateService on exactly four service ARNs, one GetSecretValue on the
# one secret, and log writes to the one log group. The role is bounded by an exact dev-boundary policy.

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

  lifecycle {
    precondition {
      condition     = var.permissions_boundary_arn != null
      error_message = "ecs_wake_enabled requires permissions_boundary_arn (exact dev-boundary policy ARN)."
    }
  }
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
  statement {
    sid       = "ReadHmacSecretOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [one(aws_secretsmanager_secret.wake[*].arn)]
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

  environment {
    variables = {
      WAKE_CLUSTER   = "dev-shared"
      WAKE_SECRET_ID = local.secret_name
      WAKE_ALWAYS    = jsonencode(values(local.always))
      WAKE_TARGETS   = jsonencode(local.targets)
    }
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
# OPEN BLOCKER (Astra): new function URLs also need lambda:InvokeFunction with the condition
# lambda:InvokedViaFunctionUrl = true. The aws provider pinned here (6.24.0) has no argument for that
# condition. aws_lambda_permission.invoked_via_function_url first appears in provider 6.28.0.
# It is NOT added here. An unconditioned InvokeFunction grant would widen direct invoke access.
# Fix: raise this root's provider to >= 6.28.0 (own lock file), then add:
#   resource "aws_lambda_permission" "wake_invoke" {
#     count                    = local.on
#     statement_id             = "AllowInvokeViaFunctionUrlOnly"
#     action                   = "lambda:InvokeFunction"
#     function_name            = one(aws_lambda_function.wake[*].function_name)
#     principal                = "*"
#     invoked_via_function_url = true
#   }
# Until then DEV wake may return 403 from the function URL. ecs_wake_enabled stays false.
resource "aws_lambda_permission" "wake_url" {
  count                  = local.on
  statement_id           = "AllowPublicUrlWithHmacGate"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = one(aws_lambda_function.wake[*].function_name)
  principal              = "*"
  function_url_auth_type = "NONE"
}
