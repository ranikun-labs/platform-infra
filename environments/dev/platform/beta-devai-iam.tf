# DevAI MCP Private Beta: execution roles for the four beta Lambda functions (definitions only; no function is in this change).
# Same pattern as lambda-dynamodb-iam.tf: permissions boundary = lambda_permissions_boundary_arn, own log group only,
# log group created by Terraform (no logs:CreateLogGroup), role name <function>-exec, policy name <function>-dynamodb.
# Allow-list per role. Every role also carries an explicit Deny (scan, query, delete, batch, transaction, PartiQL,
# table admin, and any other table). Gated by beta_infra_enabled: off creates nothing. Policy JSON outputs are computed
# regardless, so the matrix can be reviewed in plan.
# Key prefixes are the only data boundary. The table has no other key kinds, so a prefix allow-list is the full scope.

locals {
  beta_functions = {
    apply         = "${local.platform_table_env}-platform-devai-beta-apply"
    operator      = "${local.platform_table_env}-platform-devai-beta-operator"
    invite_accept = "${local.platform_table_env}-platform-devai-beta-invite-accept"
    signup_link   = "${local.platform_table_env}-platform-devai-beta-signup-link"
  }

  # Only the roles of an enabled switch. Roles, policies and log groups iterate over this map.
  beta_enabled_functions = var.beta_infra_enabled ? local.beta_functions : {}

  beta_log_group_arn = { for k, fn in local.beta_functions : k => "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${fn}:*" }

  # Allow specs: one entry per Sid. Each Sid has one action set and one prefix set, so actions never leak across prefixes.
  beta_allow_specs = {
    apply = [
      { sid = "ApplicationReadWrite", actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
    ]
    operator = [
      { sid = "OperatorApplicationReadWrite", actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
      { sid = "OperatorInviteTokenReadWrite", actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], prefixes = ["BetaInviteToken#*"] },
      { sid = "OperatorInviteSendReadWrite", actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], prefixes = ["BetaInviteSend#*"] },
    ]
    invite_accept = [
      { sid = "InviteAcceptTokenGet", actions = ["dynamodb:GetItem"], prefixes = ["BetaInviteToken#*"] },
      { sid = "InviteAcceptApplicationGetUpdate", actions = ["dynamodb:GetItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
      { sid = "InviteAcceptSignupTicketPut", actions = ["dynamodb:PutItem"], prefixes = ["BetaSignupTicket#*"] },
    ]
    signup_link = [
      { sid = "SignupLinkTicketGetPut", actions = ["dynamodb:GetItem", "dynamodb:PutItem"], prefixes = ["BetaSignupTicket#*"] },
      { sid = "SignupLinkApplicationGetUpdate", actions = ["dynamodb:GetItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
    ]
  }

  beta_allow_statements = { for k, specs in local.beta_allow_specs : k => [for s in specs : {
    Sid      = s.sid
    Effect   = "Allow"
    Action   = s.actions
    Resource = [local.beta_table_arn]
    # Null guard: an absent LeadingKeys would make ForAllValues vacuously true (same reason as snapshot_read in lambda-dynamodb-iam.tf).
    Condition = {
      "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = s.prefixes }
      Null                      = { "dynamodb:LeadingKeys" = "false" }
    }
  }] }

  # Real IAM action names. There is no "PartiQL*" prefix action: PartiQL is ExecuteStatement, BatchExecuteStatement, ExecuteTransaction.
  beta_denied_data_actions = [
    "dynamodb:DeleteItem",
    "dynamodb:Scan",
    "dynamodb:Query",
    "dynamodb:BatchGetItem",
    "dynamodb:BatchWriteItem",
    "dynamodb:TransactWriteItems",
    "dynamodb:TransactGetItems",
    "dynamodb:ExecuteStatement",
    "dynamodb:BatchExecuteStatement",
    "dynamodb:ExecuteTransaction",
    "dynamodb:DeleteTable",
    "dynamodb:UpdateTable",
    "dynamodb:UpdateTimeToLive",
  ]

  beta_deny_statements = [
    {
      Sid      = "DenyForbiddenDataActions"
      Effect   = "Deny"
      Action   = local.beta_denied_data_actions
      Resource = [local.beta_table_arn]
    },
    {
      # Any dynamodb action on any table other than this one (NotResource), for every beta role.
      Sid         = "DenyAllOtherTables"
      Effect      = "Deny"
      Action      = ["dynamodb:*"]
      NotResource = [local.beta_table_arn]
    },
  ]

  # SES: only when an identity is set. Scope is the identity ARN and its configuration set ARN, nothing else. The FROM
  # address is pinned by condition. Effective rights are this AND the platform Lambda boundary (release-boundaries).
  beta_ses_statements = local.beta_ses_enabled ? [
    {
      Sid       = "SesSendFromOneIdentity"
      Effect    = "Allow"
      Action    = ["ses:SendEmail", "ses:SendRawEmail"]
      Resource  = [var.beta_ses_identity_arn, var.beta_ses_configuration_set_arn]
      Condition = { StringEquals = { "ses:FromAddress" = var.beta_ses_from_address } }
    },
  ] : []

  beta_log_statement = { for k, fn in local.beta_functions : k => {
    # Own log group only: /aws/lambda/<function>. Stream create and event write only. First statement, relied on by the tests.
    Sid      = "OwnLogGroupWrite"
    Effect   = "Allow"
    Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    Resource = [local.beta_log_group_arn[k]]
  } }

  beta_policies = { for k, fn in local.beta_functions : k => {
    Version = "2012-10-17"
    Statement = concat(
      [local.beta_log_statement[k]],
      local.beta_allow_statements[k],
      k == "operator" ? local.beta_ses_statements : [],
      local.beta_deny_statements,
    )
  } }
}

# Roles are created only when beta_infra_enabled is true. The precondition makes a missing boundary fail the plan,
# instead of silently creating a role without a boundary.
resource "aws_iam_role" "beta_devai" {
  for_each             = local.beta_enabled_functions
  name                 = "${each.value}-exec"
  assume_role_policy   = local.u10_lambda_assume_role_json
  permissions_boundary = var.lambda_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.lambda_permissions_boundary_arn != null
      error_message = "lambda_permissions_boundary_arn is required when beta_infra_enabled is true."
    }
  }
}

resource "aws_iam_role_policy" "beta_devai" {
  for_each = local.beta_enabled_functions
  name     = "${each.value}-dynamodb"
  role     = aws_iam_role.beta_devai[each.key].name
  policy   = jsonencode(local.beta_policies[each.key])

  lifecycle {
    precondition {
      condition     = !local.beta_ses_enabled || var.beta_ses_from_address != ""
      error_message = "beta_ses_from_address is required when beta_ses_identity_arn is set."
    }
    precondition {
      condition     = !local.beta_ses_enabled || var.beta_ses_configuration_set_arn != ""
      error_message = "beta_ses_configuration_set_arn is required when beta_ses_identity_arn is set."
    }
  }
}

# Created by Terraform, not by the function (no logs:CreateLogGroup in the policy). 14 days is the DEV retention.
resource "aws_cloudwatch_log_group" "beta_devai" {
  for_each          = local.beta_enabled_functions
  name              = "/aws/lambda/${each.value}"
  retention_in_days = 14
  tags              = var.tags
}

output "beta_devai_table_name" {
  description = "Beta DynamoDB table name, or null while beta_infra_enabled is false."
  value       = one(aws_dynamodb_table.beta_devai[*].name)
}

output "beta_devai_role_arns" {
  description = "ARNs of the enabled beta Lambda roles, keyed apply, operator, invite_accept, signup_link. Empty while beta_infra_enabled is false."
  value       = { for k, r in aws_iam_role.beta_devai : k => r.arn }
}

output "beta_devai_policy_json" {
  description = "Inline policies for the four beta Lambda roles. Computed even when off, for review. Not secrets."
  value       = { for k, p in local.beta_policies : k => jsonencode(p) }
}
