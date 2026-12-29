# ---- Execution-role ceiling for product Lambdas built with modules/product-lambda (RPL-647). Default off: no products, no resource.
# One permissions boundary per product: /dev-boundary/ranikun-<product>-dev-execution. The module's exec role names it.
# The ceiling is the most the role may ever do. The module's own inline policies (exact ARNs) stay inside it.
# Mirrors the module's actions only (modules/product-lambda/main.tf: logs_policy, secrets_policy, ssm_*, dynamodb_policy).
# No IAM actions, no other product's prefix, no action outside the list below. Changing the module's actions means changing this file.
# Administrator local apply only, like the other boundaries. Apply before the product's Lambda root (the role needs its boundary).

variable "lambda_exec_boundaries" {
  description = "Product Lambda execution-role ceilings (RPL-647). Key = product (lowercase), function_name = the Lambda function name (its log group is /aws/lambda/<function_name>). Empty creates nothing. Once created, removing a product fails the plan (prevent_destroy)."
  type = map(object({
    function_name       = string
    secret_kms_key_arn  = optional(string)
    dynamodb_table_arns = optional(list(string), [])
    vpc_enabled         = optional(bool, false)
  }))
  default = {}

  validation {
    condition     = alltrue([for k, p in var.lambda_exec_boundaries : can(regex("^[a-z][a-z0-9-]{1,30}$", k))])
    error_message = "Each product key must be lowercase letters, digits and hyphens (it names the secret and SSM prefix ranikun/dev/<product>/)."
  }
  validation {
    condition     = alltrue([for p in values(var.lambda_exec_boundaries) : can(regex("^[A-Za-z0-9_-]{1,64}$", p.function_name))])
    error_message = "function_name must be one Lambda function name: letters, digits, hyphen, underscore. No wildcard, no ARN."
  }
  validation {
    condition     = alltrue([for p in values(var.lambda_exec_boundaries) : alltrue([for a in p.dynamodb_table_arns : can(regex("^arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/[A-Za-z0-9_.-]{3,255}$", a))])])
    error_message = "Each DynamoDB table ARN must be one exact table in this stack's region and account. No wildcard."
  }
  validation {
    condition     = alltrue([for p in values(var.lambda_exec_boundaries) : p.secret_kms_key_arn == null ? true : can(regex("^arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/[0-9a-f-]{36}$", p.secret_kms_key_arn))])
    error_message = "secret_kms_key_arn must be one exact KMS key ARN in this stack's region and account, or null."
  }
}

locals {
  # Statements per product. Each one is the module's own action set, limited to the product's prefix or function.
  exec_ceiling_statements = {
    for k, p in var.lambda_exec_boundaries : k => concat(
      [
        {
          # Module logs_policy: its own log group only.
          Sid      = "OwnLogGroupOnly"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = ["arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${p.function_name}:*"]
        },
        {
          # Module secrets_policy: GetSecretValue on secrets under this product's prefix. The wildcard is needed: Secrets Manager
          # adds a random 6-character suffix to each secret ARN, so the exact ARN is not known here. The module still uses exact ARNs.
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
          # Module ssm_decrypt_statement: kms:Decrypt only through SSM, and only for this product's parameter ARNs. The key ARN
          # is the account's aws/ssm key, which Terraform cannot name ahead of time (same as the platform precedent), so key/* stays.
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
      length(p.dynamodb_table_arns) == 0 ? [] : [{
        # Module dynamodb_policy: the four actions on exact table ARNs.
        Sid      = "ExactTablesOnly"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"]
        Resource = sort(tolist(p.dynamodb_table_arns))
      }],
      !p.vpc_enabled ? [] : [{
        # Only when the module uses a VPC (vpc_execution_policy_arn). AWS gives no resource scope for these ENI actions, so "*" is
        # unavoidable here. Reviewed as a known limit: it allows ENI create/describe/delete in the account, not reads of data.
        Sid      = "VpcEniForLambdaOnly"
        Effect   = "Allow"
        Action   = ["ec2:CreateNetworkInterface", "ec2:DescribeNetworkInterfaces", "ec2:DeleteNetworkInterface", "ec2:AssignPrivateIpAddresses", "ec2:UnassignPrivateIpAddresses", "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups"]
        Resource = ["*"]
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
