# ---- Execution-role ceiling for product Lambdas built with modules/product-lambda (RPL-647). Default off: no products, no resource.
# One permissions boundary per product: /dev-boundary/ranikun-<product>-dev-execution. The module's exec role names it.
# The ceiling is the most the role may ever do. The module's own inline policies (exact ARNs) stay inside it.
# Mirrors the module's actions only (modules/product-lambda/main.tf: logs_policy, secrets_policy, ssm_*).
# No IAM actions, no other product's path, no action outside the list below. Changing the module's actions means changing this file.
# Administrator local apply only, like the other boundaries. Apply before the product's Lambda root (the role needs its boundary).
#
# Scope (RPL-647 review): the product list is fixed here (finance, carelog). A new product is one more line in the list below,
# in its own PR. The function name is computed from the key (ranikun-<product>-dev-lambda), not given as input.
# Not in this version: DynamoDB (no confirmed per-product table naming rule, and the module's DynamoDB actions need a rework
# first: BatchGetItem, ConditionCheckItem, DeleteItem, index ARNs) and VPC (no function uses it yet; it needs its own review PR).

variable "lambda_exec_boundaries" {
  description = "Product Lambda execution-role ceilings (RPL-647). Key = product from the fixed list (finance, carelog). secret_kms_key_arn = the product's customer-managed secret key (optional). Empty creates nothing. Once created, removing a product fails the plan (prevent_destroy)."
  type = map(object({
    secret_kms_key_arn = optional(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for k in keys(var.lambda_exec_boundaries) : contains(["finance", "carelog"], k)])
    error_message = "lambda_exec_boundaries may contain only: finance, carelog. A new product is added to this list in its own PR."
  }
  validation {
    condition     = alltrue([for k in keys(var.lambda_exec_boundaries) : can(regex("^[a-z][a-z0-9]{1,15}$", k))])
    error_message = "Each product key must be 2-16 lowercase letters or digits, starting with a letter (same rule as modules/product-lambda)."
  }
  validation {
    condition     = alltrue([for p in values(var.lambda_exec_boundaries) : p.secret_kms_key_arn == null ? true : can(regex("^arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/[0-9a-f-]{36}$", p.secret_kms_key_arn))])
    error_message = "secret_kms_key_arn must be one exact KMS key ARN in this stack's region and account, or null. No wildcard."
  }
}

locals {
  exec_function_name = { for k, _ in var.lambda_exec_boundaries : k => "ranikun-${k}-dev-lambda" }

  # Statements per product. Each one is the module's own action set, limited to the product's function or secret/SSM path.
  exec_ceiling_statements = {
    for k, p in var.lambda_exec_boundaries : k => concat(
      [
        {
          # Module logs_policy: its own log group only (/aws/lambda/<function name>).
          Sid      = "OwnLogGroupOnly"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = ["arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${local.exec_function_name[k]}:*"]
        },
        {
          # Module secrets_policy: GetSecretValue. Design choice: the ceiling is the whole product path ranikun/dev/<product>/*,
          # not the module's exact ARNs. Exact ARNs belong to the role's inline policy, which stays inside this ceiling.
          Sid      = "OwnProductSecretsOnly"
          Effect   = "Allow"
          Action   = ["secretsmanager:GetSecretValue"]
          Resource = ["arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/${k}/*"]
        },
        {
          # Module ssm_read_statement: GetParameters under this product's SSM path only (not GetParametersByPath, not Put).
          Sid      = "OwnProductSsmParametersOnly"
          Effect   = "Allow"
          Action   = ["ssm:GetParameters"]
          Resource = ["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/${k}/*"]
        },
        {
          # Module ssm_decrypt_statement: kms:Decrypt only through SSM, and only for this product's parameter path (encryption context).
          # The key is the account's aws/ssm key, which Terraform cannot name ahead of time (same as the platform precedent), so key/* stays.
          Sid      = "DecryptOwnSsmKeyViaSsm"
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
          Condition = {
            StringEquals = { "kms:ViaService" = "ssm.${var.aws_region}.amazonaws.com" }
            StringLike   = { "kms:EncryptionContext:PARAMETER_ARN" = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/${k}/*" }
          }
        },
      ],
      p.secret_kms_key_arn == null ? [] : [{
        # Module secrets_policy: only when the secrets use a customer-managed key, Decrypt on that exact key via Secrets Manager.
        Sid       = "DecryptOwnSecretKeyViaSecretsManager"
        Effect    = "Allow"
        Action    = ["kms:Decrypt"]
        Resource  = [p.secret_kms_key_arn]
        Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${var.aws_region}.amazonaws.com" } }
      }],
    )
  }
}

resource "aws_iam_policy" "lambda_exec" {
  for_each = var.lambda_exec_boundaries
  name     = "ranikun-${each.key}-dev-execution"
  path     = "/dev-boundary/"
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = local.exec_ceiling_statements[each.key]
  })

  lifecycle {
    prevent_destroy = true
  }
}

output "lambda_exec_boundary_arns" {
  description = "ARN per product of /dev-boundary/ranikun-<product>-dev-execution. The product's exec role names this boundary. Empty while the input is empty."
  value       = { for product, policy in aws_iam_policy.lambda_exec : product => policy.arn }
}
