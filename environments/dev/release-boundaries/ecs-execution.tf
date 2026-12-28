# ECS execution role ceilings for SSM parameter reads (RPL-636). Off by default: with ecs_execution_boundary_enabled = false
# this file creates nothing. Administrator local apply only, after Owner approval. CI never applies this root.
#
# What a ceiling is: a permissions boundary caps the actions a role may ever be granted. It grants nothing. The effective
# permission of the role is the intersection of its own policy and this ceiling, so the ceiling must allow every action
# and repository the module's execution policy uses, or the task fails to start. The three ceilings here are NOT attached
# to any role. Attaching is a separate, per-service step (docs/runbooks/dev-ecs-execution-boundary.md).
#
# Allowed per service (no wildcard path, no GetParameter, GetParametersByPath, GetParameterHistory or PutParameter):
#   * ecr:GetAuthorizationToken on "*" (no resource-level support).
#   * Pull (BatchCheckLayerAvailability, BatchGetImage, GetDownloadUrlForLayer) on the app repository and the module's
#     additional repositories (gateway: sidecar image repository, which may be the app repository itself; core: trust-init;
#     carelog: tls-proxy). Nothing else. The sidecar repository must match the live task definition's image.
#   * logs:CreateLogStream, logs:PutLogEvents on the service's own log group (its streams only).
#   * secretsmanager:GetSecretValue on the exact old Secrets Manager ARNs.
#   * ssm:GetParameters on the exact SSM parameter ARNs of this service.
#   * kms:Decrypt for the SSM parameters: default aws/ssm key (key/*) only through SSM and only for these exact parameter
#     ARNs (encryption context), or the one dedicated key ARN given. Whether the default key needs this at all is UNKNOWN
#     (see the runbook; the one-time SSM read check decides).
#   * kms:Decrypt for Secrets Manager customer keys (exact ARNs), only through the Secrets Manager endpoint of this region.
#   * Explicit Deny for iam:* and sts:* (same as the Finance execution boundary).
#
# Name checks do not stop an administrator from typing a Secrets Manager ARN that belongs to someone else. They only refuse
# shapes (wildcards, other services, Finance, migrate-db). The reviewed input is the control.

locals {
  ecs_execution_boundary_names = {
    carelog = "ranikun-carelog-dev-api-execution-ssm"
    core    = "ranikun-platform-dev-core-execution-ssm"
    gateway = "ranikun-platform-dev-gateway-execution-ssm"
  }

  ecs_execution_documents = {
    for k, v in var.ecs_execution_boundary_inputs : k => {
      Version = "2012-10-17"
      Statement = concat(
        [for s in [
          {
            Sid      = "EcrAuthToken"
            Effect   = "Allow"
            Action   = ["ecr:GetAuthorizationToken"]
            Resource = ["*"]
          },
          {
            Sid    = "EcrPullOwnRepositories"
            Effect = "Allow"
            Action = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
            # distinct: a sidecar on the app repository is listed once (same as modules/ecs-service).
            Resource = [for n in distinct(sort(concat([v.ecr_repository_name], tolist(v.additional_ecr_repository_names)))) :
            "arn:aws:ecr:${var.aws_region}:${var.aws_account_id}:repository/${n}"]
          },
          {
            Sid      = "OwnLogStreamsWrite"
            Effect   = "Allow"
            Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
            Resource = ["arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${v.log_group_name}:*"]
          },
          {
            Sid      = "DenyIamAndSts"
            Effect   = "Deny"
            Action   = ["iam:*", "sts:*"]
            Resource = ["*"]
          },
        ] : s],
        [for s in [
          {
            Sid      = "RuntimeSecretsExact"
            Effect   = "Allow"
            Action   = ["secretsmanager:GetSecretValue"]
            Resource = tolist(v.old_secret_arns)
          },
        ] : s if length(v.old_secret_arns) > 0],
        [for s in [
          {
            Sid      = "ReadOwnSsmParametersExact"
            Effect   = "Allow"
            Action   = ["ssm:GetParameters"]
            Resource = [for n in sort(tolist(v.ssm_parameter_names)) : "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${n}"]
          },
        ] : s if length(v.ssm_parameter_names) > 0],
        [for s in [
          {
            Sid      = "DecryptSsmParameterKey"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = v.ssm_kms_key_arn == null ? ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"] : [v.ssm_kms_key_arn]
            Condition = {
              StringEquals = {
                "kms:ViaService"                      = "ssm.${var.aws_region}.amazonaws.com"
                "kms:EncryptionContext:PARAMETER_ARN" = [for n in sort(tolist(v.ssm_parameter_names)) : "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${n}"]
              }
            }
          },
        ] : s if length(v.ssm_parameter_names) > 0],
        [for s in [
          {
            Sid      = "DecryptSecretsManagerCustomerKeys"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = tolist(v.secretsmanager_kms_key_arns)
            Condition = {
              StringEquals = { "kms:ViaService" = "secretsmanager.${var.aws_region}.amazonaws.com" }
            }
          },
        ] : s if length(v.secretsmanager_kms_key_arns) > 0],
      )
    }
  }
}

# Each ceiling checks its own inputs. Completeness (all three keys present when on) is checked on the output below.
resource "aws_iam_policy" "ecs_execution" {
  for_each = var.ecs_execution_boundary_enabled ? var.ecs_execution_boundary_inputs : {}

  name   = local.ecs_execution_boundary_names[each.key]
  path   = "/dev-boundary/"
  policy = jsonencode(local.ecs_execution_documents[each.key])

  lifecycle {
    # Same as the other boundaries: a ceiling still referenced by a role must not be destroyed. Turning the switch off
    # after creation therefore fails the plan. Roll back by moving the role's ARN, never by deleting the policy.
    prevent_destroy = true

    precondition {
      condition     = alltrue([for a in each.value.old_secret_arns : split(":", a)[3] == var.aws_region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every old Secrets Manager ARN must be in this DEV region and account. Values are not shown."
    }

    precondition {
      condition     = each.value.ssm_kms_key_arn == null ? true : (split(":", each.value.ssm_kms_key_arn)[3] == var.aws_region && split(":", each.value.ssm_kms_key_arn)[4] == var.aws_account_id)
      error_message = "The SSM KMS key must be in this DEV region and account."
    }

    precondition {
      condition     = alltrue([for a in each.value.secretsmanager_kms_key_arns : split(":", a)[3] == var.aws_region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every Secrets Manager KMS key must be in this DEV region and account."
    }
  }
}

# Consumers take these by ARN only (service execution_permissions_boundary_arn). Null for every key while the switch is off.
output "ecs_execution_boundary_arns" {
  description = "ARN per service of the ECS execution ceiling (carelog, core, gateway), null while ecs_execution_boundary_enabled is false. Not attached to any role by this root. Attaching is a separate Owner-gated step (docs/runbooks/dev-ecs-execution-boundary.md)."
  value = {
    for k in ["carelog", "core", "gateway"] : k => one([for ek, p in aws_iam_policy.ecs_execution : p.arn if ek == k])
  }

  precondition {
    condition     = !var.ecs_execution_boundary_enabled || alltrue([for k in ["carelog", "core", "gateway"] : contains(keys(var.ecs_execution_boundary_inputs), k)])
    error_message = "When the switch is on, the inputs must contain all three keys: carelog, core, gateway."
  }
}
