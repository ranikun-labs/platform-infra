# U-10 Lambda 4종의 최소 DynamoDB 권한 (design: platform-v2-auth-contract.md §17.3, §17.2.a–d, §9.6.1).
# Roles and their log groups only. No Lambda functions are created here, and nothing is deployed by this file.
# Each role is gated behind its own flag in u10_lambda_roles_enabled (all default false), so the current DEV plan creates
# nothing. Intended order: oauth and mcp_resource first, then snapshot_revoke and snapshot_read.
# Each role is a separate function role (§9.6.6, O-14). Allow-list only: anything not listed is implicitly denied.
# Table and index ARNs are built from the Terraform-created table names, so nothing is hand-typed (§17.1).

# Per-role switches (§17.3). A role enabled here gets its execution role, inline policy and /aws/lambda/<function> log group.
variable "u10_lambda_roles_enabled" {
  description = "Per-role switches for the U-10 Lambda execution roles (§17.3): oauth, mcp_resource, snapshot_revoke, snapshot_read. Keep all false until the Lambda PR is approved. All false plans nothing."
  type = object({
    oauth           = optional(bool, false)
    mcp_resource    = optional(bool, false)
    snapshot_revoke = optional(bool, false)
    snapshot_read   = optional(bool, false)
  })
  default = {
    oauth           = false
    mcp_resource    = false
    snapshot_revoke = false
    snapshot_read   = false
  }
}

variable "lambda_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-lambda, created in environments/dev/release-boundaries. Required when any u10_lambda_roles_enabled entry is true. Null keeps the plan empty."
  type        = string
  default     = null
  validation {
    condition     = var.lambda_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-lambda$", var.lambda_permissions_boundary_arn))
    error_message = "lambda_permissions_boundary_arn must be null or the dev-platform-lambda boundary ARN under /dev-boundary/."
  }
}

# RPL-633: the mcp_resource role gets its own ceiling while mcp_document_hub_invoke_enabled is on. A direct ARN here wins;
# null builds the ARN from aws_account_id (local.mcp_dedicated_boundary_arn). Order: apply the dedicated ceiling in release-boundaries
# (document_hub_mcp_boundary_enabled) FIRST. If this root goes first, the role update fails because the policy does not exist yet.
# Rollback: turn mcp_document_hub_invoke_enabled off. The role then returns to the shared ceiling.
variable "mcp_resource_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-mcp-resource (RPL-633). Null = computed from aws_account_id while the invoke switch is on, otherwise the shared dev-platform-lambda ceiling."
  type        = string
  default     = null
  validation {
    condition     = var.mcp_resource_permissions_boundary_arn == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-mcp-resource$", var.mcp_resource_permissions_boundary_arn))
    error_message = "mcp_resource_permissions_boundary_arn must be null or the dev-platform-mcp-resource boundary ARN under /dev-boundary/."
  }
}

variable "mcp_document_hub_invoke_enabled" {
  description = "Let the mcp_resource role invoke the mcp alias of the document hub Lambda (RPL-633). Off by default. Turn on only after the dedicated mcp_resource ceiling (release-boundaries) is applied. When on, the ceiling ARN is built from aws_account_id unless mcp_resource_permissions_boundary_arn is given."
  type        = bool
  default     = false
}

locals {
  # RPL-633: one alias, never the bare function or the web alias. The function name is fixed in the document-hub root.
  # Empty list when the switch is off, so the MCP policy JSON stays identical.
  mcp_document_hub_invoke_statements = var.mcp_document_hub_invoke_enabled ? [
    {
      Sid      = "DocumentHubMcpAliasInvoke"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.platform_table_env}-platform-document-hub:mcp"]
    },
  ] : []

  # RPL-633: the mcp_resource ceiling. A direct ARN wins. While the switch is on and no ARN is given, the dedicated ARN is built
  # from aws_account_id (no account number in code). Off and no ARN: null, so the shared dev-platform-lambda ceiling stays.
  mcp_dedicated_boundary_arn = var.mcp_resource_permissions_boundary_arn != null ? var.mcp_resource_permissions_boundary_arn : (var.mcp_document_hub_invoke_enabled ? "arn:aws:iam::${var.aws_account_id}:policy/dev-boundary/dev-platform-mcp-resource" : null)

  # Function names are placeholders. Naming is not defined in §17, and the Lambda PR must use the same names,
  # because the log group path /aws/lambda/<name> is derived from them (see open questions in the PR).
  u10_lambda_functions = {
    oauth           = "${local.platform_table_env}-platform-oauth"
    mcp_resource    = "${local.platform_table_env}-platform-mcp-resource"
    snapshot_revoke = "${local.platform_table_env}-platform-snapshot-revoke"
    snapshot_read   = "${local.platform_table_env}-platform-snapshot-read"
  }

  # Only the enabled roles. Roles, inline policies and log groups all iterate over this map.
  u10_enabled_functions = { for k, fn in local.u10_lambda_functions : k => fn if var.u10_lambda_roles_enabled[k] }

  u10_ddb_arn_prefix = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table"

  u10_account_status_arn      = "${local.u10_ddb_arn_prefix}/${aws_dynamodb_table.account_status.name}"
  u10_identity_handoff_arn    = "${local.u10_ddb_arn_prefix}/${aws_dynamodb_table.identity_handoff.name}"
  u10_oauth_state_arn         = "${local.u10_ddb_arn_prefix}/${aws_dynamodb_table.oauth_state.name}"
  u10_snapshot_revocation_arn = "${local.u10_ddb_arn_prefix}/${aws_dynamodb_table.snapshot_session_revocation.name}"
  u10_oauth_state_index_arns  = [for n in ["grantId-index", "uid-index", "userCode-index"] : "${local.u10_oauth_state_arn}/index/${n}"]

  u10_lambda_assume_role_json = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "LambdaAssume"
      Effect    = "Allow"
      Action    = ["sts:AssumeRole"]
      Principal = { Service = ["lambda.amazonaws.com"] }
    }]
  })

  # Own log group only: /aws/lambda/<function>. Only stream create and event write. No CreateLogGroup (see open questions).
  u10_log_group_arn = { for k, fn in local.u10_lambda_functions : k => "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${fn}:*" }

  # RPL-448 M-20 1차 (§17.2.c.1, §17.3, T12): Query on revoke-retry-index only, no other action, no Scan.
  # Empty list when the switch is off, so the OAuth policy JSON stays identical to main.
  m20_oauth_revoke_retry_statements = var.m20_revoke_retry_enabled ? [
    {
      Sid      = "OauthStateRevokeRetryIndexQuery"
      Effect   = "Allow"
      Action   = ["dynamodb:Query"]
      Resource = ["${local.u10_oauth_state_arn}/index/${local.m20_revoke_retry_index_name}"]
    },
  ] : []

  # RPL-448: the OAuth Lambda reads exactly two SSM SecureString parameters (AWS managed key alias/aws/ssm).
  # Names are fixed by the contract (env vars OAUTH_PROVIDER_JWK_PARAM / OAUTH_COOKIE_KEYS_PARAM). The parameters
  # themselves are created out of band, never in Terraform state. No GetParameters, no path read, no wildcard.
  u10_oauth_ssm_param_names = [
    "/${local.platform_table_env}/platform/oauth/provider-jwk",
    "/${local.platform_table_env}/platform/oauth/cookie-keys",
  ]
  u10_oauth_ssm_param_arns = [for n in local.u10_oauth_ssm_param_names : "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${n}"]

  u10_lambda_policies = {
    # OAuth Lambda (§17.3): account-status read, handoff consume only, oauth-state token/grant access, index Query.
    oauth = {
      Version = "2012-10-17"
      Statement = concat([
        {
          Sid      = "OwnLogGroupWrite"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = [local.u10_log_group_arn.oauth]
        },
        {
          # ConsistentRead is an app rule (no IAM key for it). PutItem and all writes are denied.
          # ConditionCheckItem (RPL-447): the code-issue transaction (assemble.mjs issueGuard, oh-my-ai 7db9d3bf) checks
          # mcpRevokedAfter on this table inside TransactWriteItems. Without it the authorization code issue is denied.
          # It is a check only: a ConditionCheck never changes the item.
          Sid      = "AccountStatusGetAndConditionCheck"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
          Resource = [local.u10_account_status_arn]
        },
        {
          # §17.2.b: one conditional UpdateItem consumes the nonce. ReturnValues must be ALL_NEW (returns accountId).
          # No GetItem and no PutItem (Core writes nonces).
          Sid       = "IdentityHandoffConsumeOnly"
          Effect    = "Allow"
          Action    = ["dynamodb:UpdateItem"]
          Resource  = [local.u10_identity_handoff_arn]
          Condition = { StringEquals = { "dynamodb:ReturnValues" = ["ALL_NEW"] } }
        },
        {
          # §17.3: token, code, session, interaction and grant records. DeleteItem is for token-row cleanup only.
          # ConditionCheckItem is for the grant check inside a transaction (T11).
          Sid      = "OauthStateRecordAccess"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:ConditionCheckItem"]
          Resource = [local.u10_oauth_state_arn]
        },
        {
          # §17.3: Query on the three indexes. Verification never uses them (§4.7), but the matrix allows them (T12).
          Sid      = "OauthStateIndexQuery"
          Effect   = "Allow"
          Action   = ["dynamodb:Query"]
          Resource = local.u10_oauth_state_index_arns
        },
        {
          # Narrowing beyond the matrix (contract §17.3 says IAM cannot block Grant deletes). Grant# rows are never
          # deleted (§17.2.c, PR #415), so IAM denies DeleteItem on them. The table-level Allow above still covers token rows.
          Sid       = "DenyGrantRecordDelete"
          Effect    = "Deny"
          Action    = ["dynamodb:DeleteItem"]
          Resource  = [local.u10_oauth_state_arn]
          Condition = { "ForAnyValue:StringLike" = { "dynamodb:LeadingKeys" = ["Grant#*"] } }
        },
        {
          Sid      = "OauthSsmParamRead"
          Effect   = "Allow"
          Action   = ["ssm:GetParameter"]
          Resource = local.u10_oauth_ssm_param_arns
        },
        {
          # alias/aws/ssm key id is account-specific and not managed here, so Resource is key/* and the grant is
          # narrowed by SSM as the caller and by the encryption context (the two parameter ARNs).
          Sid      = "OauthSsmKmsDecrypt"
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
          Condition = {
            StringEquals = {
              "kms:ViaService"                      = "ssm.${var.aws_region}.amazonaws.com"
              "kms:EncryptionContext:PARAMETER_ARN" = local.u10_oauth_ssm_param_arns
            }
          }
        },
      ], local.m20_oauth_revoke_retry_statements)
    }

    # MCP resource Lambda (§17.3, §4.7): read only. oauth-state reads limited to AccessToken# and Grant# keys.
    mcp_resource = {
      Version = "2012-10-17"
      Statement = concat([
        {
          Sid      = "OwnLogGroupWrite"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = [local.u10_log_group_arn.mcp_resource]
        },
        {
          Sid      = "AccountStatusGetOnly"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem"]
          Resource = [local.u10_account_status_arn]
        },
        {
          Sid      = "OauthStateGetAccessTokenAndGrantKeys"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem"]
          Resource = [local.u10_oauth_state_arn]
          # Null guard: an absent LeadingKeys key would make ForAllValues vacuously true (same reason as snapshot_read).
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["AccessToken#*", "Grant#*"] }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
      ], local.mcp_document_hub_invoke_statements)
    }

    # Revoke Lambda (§17.2.d, §9.6.1, O-14): one UpdateItem on the revocation table. Attribute and ReturnValues
    # conditions from §17.2.d. ttl is not in the attribute list, so it cannot be written.
    snapshot_revoke = {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "OwnLogGroupWrite"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = [local.u10_log_group_arn.snapshot_revoke]
        },
        {
          Sid      = "SnapshotRevocationUpdateOnly"
          Effect   = "Allow"
          Action   = ["dynamodb:UpdateItem"]
          Resource = [local.u10_snapshot_revocation_arn]
          Condition = {
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "sid", "revokedAt", "serverRevokeState", "pendingRevoke"] }
            Null                        = { "dynamodb:Attributes" = "false" }
            StringEquals                = { "dynamodb:ReturnValues" = ["NONE"] }
          }
        },
      ]
    }

    # Snapshot read Lambda (§17.3): GetItem only. account-status returns only revokedAfter (N2, M-19, MUST).
    snapshot_read = {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "OwnLogGroupWrite"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = [local.u10_log_group_arn.snapshot_read]
        },
        {
          # F1: a GetItem without ProjectionExpression has no dynamodb:Attributes key. ForAllValues over an absent key
          # is vacuously true, so the Allow would grant a full-row read. Null = false forces a projection.
          # accountId is the table hash key (dynamodb-platform.tf), so it is allowed in the projection next to revokedAfter.
          Sid      = "AccountStatusGetRevokedAfterOnly"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem"]
          Resource = [local.u10_account_status_arn]
          Condition = {
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "revokedAfter"] }
            Null                        = { "dynamodb:Attributes" = "false" }
          }
        },
        {
          Sid      = "SnapshotRevocationGetOnly"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem"]
          Resource = [local.u10_snapshot_revocation_arn]
        },
      ]
    }
  }
}

# Roles are created only for enabled roles. The precondition makes a missing boundary fail the plan, instead of
# silently creating a role without a boundary.
resource "aws_iam_role" "u10_lambda" {
  for_each           = local.u10_enabled_functions
  name               = "${each.value}-exec"
  assume_role_policy = local.u10_lambda_assume_role_json
  # RPL-633: only mcp_resource switches to its own ceiling. Null (switch off, no ARN) keeps the shared one for every role.
  permissions_boundary = each.key == "mcp_resource" && local.mcp_dedicated_boundary_arn != null ? local.mcp_dedicated_boundary_arn : var.lambda_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.lambda_permissions_boundary_arn != null
      error_message = "lambda_permissions_boundary_arn is required when an u10_lambda_roles_enabled entry is true."
    }
    # The invoke grant is not in the shared ceiling. While the switch is on, mcp_resource must not fall back to it.
    precondition {
      condition     = each.key != "mcp_resource" || !var.mcp_document_hub_invoke_enabled || local.mcp_dedicated_boundary_arn != var.lambda_permissions_boundary_arn
      error_message = "mcp_document_hub_invoke_enabled needs the dedicated mcp_resource ceiling, not the shared one: the shared ceiling has no lambda:InvokeFunction."
    }
  }
}

resource "aws_iam_role_policy" "u10_lambda" {
  for_each = local.u10_enabled_functions
  name     = "${each.value}-dynamodb"
  role     = aws_iam_role.u10_lambda[each.key].name
  policy   = jsonencode(local.u10_lambda_policies[each.key])
}

# Created by Terraform, not by the function. The Lambda execution role has no logs:CreateLogGroup (see
# u10_log_group_arn), so without this group the first invocation could not create it. 14 days is the DEV retention.
resource "aws_cloudwatch_log_group" "u10_lambda" {
  for_each          = local.u10_enabled_functions
  name              = "/aws/lambda/${each.value}"
  retention_in_days = 14
  tags              = var.tags
}

output "u10_lambda_policy_json" {
  description = "Inline identity policies for the four U-10 Lambda roles, keyed oauth, mcp_resource, snapshot_revoke, snapshot_read. Not secrets. Reviewed in plan and tests."
  value       = { for k, p in local.u10_lambda_policies : k => jsonencode(p) }
}

output "u10_lambda_role_arns" {
  description = "ARNs of the enabled U-10 Lambda roles. Empty map while every u10_lambda_roles_enabled entry is false."
  value       = { for k, r in aws_iam_role.u10_lambda : k => r.arn }
}
