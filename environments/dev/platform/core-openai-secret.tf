# Opt-in: Core-dedicated OpenAI API key injected into the DEV Core task via secrets[] (ECS pulls the value at task start).
# Default (enabled = false) creates nothing and leaves the Core task definition and execution role unchanged.
# The secret itself is created by the Owner, not by this root (see docs/dev-ecs-runbook.md, "Core OpenAI 시크릿 주입").
# Inputs are ARNs and key names only. Never put a secret value in tfvars, state inputs or this file.

variable "core_openai_secret" {
  description = "Opt-in Core OpenAI key injection. secret_arn is the exact Core-dedicated Secrets Manager ARN (ranikun/dev/core/openai-XXXXXX). json_key optionally selects a JSON field. kms_key_arn is needed only for a customer-managed KMS key."
  type = object({
    enabled                      = optional(bool, false)
    boundary_permission_verified = optional(bool, false)
    secret_arn                   = optional(string)
    json_key                     = optional(string)
    kms_key_arn                  = optional(string)
  })
  default = {}

  validation {
    condition     = !var.core_openai_secret.enabled || var.core_openai_secret.secret_arn != null
    error_message = "core_openai_secret.secret_arn is required when core_openai_secret.enabled is true."
  }
  # This is an explicit owner attestation, not proof that the live IAM boundary allows the action.
  validation {
    condition     = !var.core_openai_secret.enabled || var.core_openai_secret.boundary_permission_verified
    error_message = "Before enabling, verify the live execution role permissions boundary permits GetSecretValue and required KMS decrypt, then explicitly attest boundary_permission_verified."
  }
  # Exact Core-dedicated name and this root's account and region. Name is exact, so shared, admin and other-service
  # secrets (for example ranikun/dev/shared-db-admin) cannot match. The 6-character suffix is the Secrets Manager ARN suffix.
  validation {
    condition = var.core_openai_secret.secret_arn == null || can(regex(
      "^arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/core/openai-[A-Za-z0-9]{6}$",
    var.core_openai_secret.secret_arn))
    error_message = "core_openai_secret.secret_arn must be the exact Core-dedicated ARN arn:aws:secretsmanager:<aws_region>:<aws_account_id>:secret:ranikun/dev/core/openai-XXXXXX (no shared, admin or other-service names, no version suffix)."
  }
  validation {
    condition     = var.core_openai_secret.json_key == null || (var.core_openai_secret.enabled && can(regex("^[A-Za-z0-9_.-]{1,64}$", var.core_openai_secret.json_key)))
    error_message = "core_openai_secret.json_key requires enabled = true and must be 1-64 characters of letters, digits, underscore, dot or hyphen."
  }
  validation {
    condition = var.core_openai_secret.kms_key_arn == null || (var.core_openai_secret.enabled && can(regex(
      "^arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/[0-9a-f-]{36}$",
    var.core_openai_secret.kms_key_arn)))
    error_message = "core_openai_secret.kms_key_arn requires enabled = true and must be a customer-managed key ID ARN in this account and region (not an alias ARN, and not aws/secretsmanager)."
  }
  # The key must come only from secrets[]; a same-named entry in core_runtime.secrets would be silently overridden by merge.
  validation {
    condition     = !contains(keys(var.core_runtime.secrets), "OPENAI_API_KEY")
    error_message = "core_runtime.secrets must not contain OPENAI_API_KEY; use core_openai_secret."
  }
}

locals {
  core_openai_on = var.core_openai_secret.enabled

  # Exact ARN (or ARN plus JSON key selector) for ECS secrets[]. Empty map when off, so the Core container is unchanged.
  core_openai_secret_map = local.core_openai_on ? {
    OPENAI_API_KEY = var.core_openai_secret.json_key == null ? var.core_openai_secret.secret_arn : "${var.core_openai_secret.secret_arn}:${var.core_openai_secret.json_key}::"
  } : {}

  core_execution_role_name = regex("[^/]+$", module.core.execution_role_arn)
}

# Separate inline policy on the Core execution role, not execution_secret_arns: the module's shared statement also grants
# ssm:GetParameters and would widen this secret's scope. Least privilege: one secret ARN, plus kms:Decrypt only with a
# customer-managed key, restricted to Secrets Manager calls for that same secret.
# Not using a -?????? wildcard: the input is already the exact ARN, and a wildcard would also match any other secret
# whose name starts the same way.
resource "aws_iam_role_policy" "core_openai_secret_read" {
  count = local.core_openai_on ? 1 : 0
  name  = "core-openai-secret-read"
  role  = local.core_execution_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid      = "ReadCoreOpenAiSecret"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = var.core_openai_secret.secret_arn
      }],
      var.core_openai_secret.kms_key_arn == null ? [] : [{
        Sid      = "DecryptCoreOpenAiSecretKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = var.core_openai_secret.kms_key_arn
        Condition = {
          StringEquals = {
            "kms:ViaService"                  = "secretsmanager.${var.aws_region}.amazonaws.com"
            "kms:EncryptionContext:SecretARN" = var.core_openai_secret.secret_arn
          }
        }
      }]
    )
  })
}
