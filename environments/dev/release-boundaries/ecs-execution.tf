# ECS execution role ceilings for SSM parameter reads (RPL-636). Off by default: with ecs_execution_boundary_enabled = false
# this file creates nothing. Administrator local apply only, after Owner approval. CI never applies this root.
#
# What a ceiling is: a permissions boundary caps the actions a role may ever be granted. It grants nothing. The effective
# permission of the role is the intersection of its own policy and this ceiling, so the ceiling must allow every action
# the role's policy uses, or the task fails to start. The four ceilings here are NOT attached to any role. Attaching is a
# separate, per-service step (docs/runbooks/dev-ecs-execution-boundary.md). The existing live ceilings are not changed.
#
# Allowed per service (no wildcard path, no GetParameter, GetParametersByPath, GetParameterHistory or PutParameter):
#   * ecr:GetAuthorizationToken on "*" (no resource-level support); pulls only from the service's own repository.
#   * logs:CreateLogStream, logs:PutLogEvents on the service's own log group (its streams only).
#   * secretsmanager:GetSecretValue on the exact old Secrets Manager ARNs (kept while the transition needs both copies).
#   * ssm:GetParameters on the exact SSM parameter ARNs listed for this service (not GetParameter, not a path).
#   * kms:Decrypt on one exact customer key, only when kms:ViaService is the SSM endpoint of this region (only if a
#     dedicated key is used).
#   * Explicit Deny for iam:* and sts:* (same as the Finance execution boundary).

locals {
  ecs_execution_boundary_names = {
    carelog = "ranikun-carelog-dev-api-execution-ssm"
    core    = "ranikun-platform-dev-core-execution-ssm"
    gateway = "ranikun-platform-dev-gateway-execution-ssm"
    migrate = "dev-carelog-migrate-execution-ssm"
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
            Sid      = "EcrPullOwnRepository"
            Effect   = "Allow"
            Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
            Resource = ["arn:aws:ecr:${var.aws_region}:${var.aws_account_id}:repository/${v.ecr_repository_name}"]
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
            Resource = [for n in v.ssm_parameter_names : "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${n}"]
          },
        ] : s if length(v.ssm_parameter_names) > 0],
        [for s in [
          {
            Sid       = "DecryptParameterKeyViaSsm"
            Effect    = "Allow"
            Action    = ["kms:Decrypt"]
            Resource  = [v.kms_key_arn]
            Condition = { StringEquals = { "kms:ViaService" = "ssm.${var.aws_region}.amazonaws.com" } }
          },
        ] : s if v.kms_key_arn != null],
      )
    }
  }
}

# Each ceiling checks its own inputs. Completeness (all four keys present when on) is checked on the output below.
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
      condition     = each.key == "migrate" ? length(each.value.ssm_parameter_names) == 0 : length(each.value.ssm_parameter_names) > 0
      error_message = "When the switch is on, carelog, core and gateway need at least one SSM parameter name; migrate needs none. Values are not shown."
    }

    precondition {
      condition     = alltrue([for a in each.value.old_secret_arns : split(":", a)[3] == var.aws_region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every old Secrets Manager ARN must be in this DEV region and account. Values are not shown."
    }

    precondition {
      condition     = each.value.kms_key_arn == null ? true : (split(":", each.value.kms_key_arn)[3] == var.aws_region && split(":", each.value.kms_key_arn)[4] == var.aws_account_id)
      error_message = "The KMS key must be in this DEV region and account."
    }
  }
}

# Consumers take these by ARN only (service execution_permissions_boundary_arn). Null for every key while the switch is off.
output "ecs_execution_boundary_arns" {
  description = "ARN per service of the ECS execution ceiling (carelog, core, gateway, migrate), null while ecs_execution_boundary_enabled is false. Not attached to any role by this root. Attaching is a separate Owner-gated step (docs/runbooks/dev-ecs-execution-boundary.md)."
  value = {
    for k in ["carelog", "core", "gateway", "migrate"] : k => one([for ek, p in aws_iam_policy.ecs_execution : p.arn if ek == k])
  }

  precondition {
    condition     = !var.ecs_execution_boundary_enabled || alltrue([for k in ["carelog", "core", "gateway", "migrate"] : contains(keys(var.ecs_execution_boundary_inputs), k)])
    error_message = "When the switch is on, the inputs must contain all four keys: carelog, core, gateway, migrate."
  }
}
