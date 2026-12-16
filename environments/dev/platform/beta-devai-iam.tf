# DevAI MCP Private Beta: execution roles for the four beta Lambda functions (definitions only; no function is in this change).
# Same pattern as lambda-dynamodb-iam.tf, but the permissions boundary is beta_permissions_boundary_arn (dev-platform-beta-lambda),
# never the shared lambda_permissions_boundary_arn. Own log group only,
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
  # Each action is backed by a call in oh-my-ai PR #452 (feat/RPL-464-beta-invite-modules). Evidence table: PR description.
  # No transactional call exists in #452, so no transactional allow is granted (see DenyTransactionalItemCalls).
  beta_allow_specs = {
    apply = [
      # application-store.mjs: putIfAbsent (submit), get (idempotent re-read, status view). No UpdateItem path.
      { sid = "ApplicationGetPut", actions = ["dynamodb:GetItem", "dynamodb:PutItem"], prefixes = ["BetaApplication#*"] },
    ]
    operator = [
      # operator.mjs reissue/recover (get, updateIf, rollback), invite-send.mjs (get, updateIf), decideApplication (updateIf).
      { sid = "OperatorApplicationGetUpdate", actions = ["dynamodb:GetItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
      # operator.mjs:172 and invite-store.mjs:63 (issue): putIfAbsent of the token lookup. Never read or updated.
      { sid = "OperatorInviteTokenPut", actions = ["dynamodb:PutItem"], prefixes = ["BetaInviteToken#*"] },
      # invite-send.mjs:83 putIfAbsent, :92 and :136 get, :60 updateIf.
      { sid = "OperatorInviteSendGetPutUpdate", actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], prefixes = ["BetaInviteSend#*"] },
      # operator.mjs:245 putIfAbsent: Owner-triggered ticket replacement (recoverSignupTicket). Confirmed in PR #452.
      { sid = "OperatorSignupTicketPut", actions = ["dynamodb:PutItem"], prefixes = ["BetaSignupTicket#*"] },
      # RPL-525: DeleteItem is limited to the four prefixes the operator writes (conditional deletes inside TransactWriteItems).
      # Every item action in a transaction is authorized separately with its own LeadingKeys, so this statement covers them too.
      { sid = "OperatorDeleteItemPrefixes", actions = ["dynamodb:DeleteItem"], prefixes = ["BetaApplication#*", "BetaInviteToken#*", "BetaSignupTicket#*", "BetaInviteSend#*"] },
    ]
    invite_accept = [
      { sid = "InviteAcceptTokenGet", actions = ["dynamodb:GetItem"], prefixes = ["BetaInviteToken#*"] },
      { sid = "InviteAcceptApplicationGetUpdate", actions = ["dynamodb:GetItem", "dynamodb:UpdateItem"], prefixes = ["BetaApplication#*"] },
      { sid = "InviteAcceptSignupTicketPut", actions = ["dynamodb:PutItem"], prefixes = ["BetaSignupTicket#*"] },
    ]
    signup_link = [
      # signup-store.mjs:27 get. No ticket write in this role: tickets are written by invite_accept and operator only.
      { sid = "SignupLinkTicketGet", actions = ["dynamodb:GetItem"], prefixes = ["BetaSignupTicket#*"] },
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

  # Real IAM action names (AWS service authorization reference, DynamoDB actions table). TransactWriteItems,
  # TransactGetItems, ExecuteStatement, BatchExecuteStatement and ExecuteTransaction are NOT IAM actions: a Deny on them
  # matches nothing. Transactions are authorized per item action, so they are denied by DenyTransactionalItemCalls below.
  # PartiQL is authorized as PartiQLSelect, PartiQLInsert, PartiQLUpdate and PartiQLDelete.
  beta_denied_data_actions = [
    "dynamodb:DeleteItem",
    "dynamodb:Scan",
    "dynamodb:Query",
    "dynamodb:BatchGetItem",
    "dynamodb:BatchWriteItem",
    "dynamodb:PartiQLSelect",
    "dynamodb:PartiQLInsert",
    "dynamodb:PartiQLUpdate",
    "dynamodb:PartiQLDelete",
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
      # Item actions made inside a transaction carry dynamodb:EnclosingOperation. This Deny is the enforcement for apply and
      # signup_link (both transaction values). The operator and invite_accept use their own variants below (RPL-523, RPL-529).
      Sid       = "DenyTransactionalItemCalls"
      Effect    = "Deny"
      Action    = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:ConditionCheckItem"]
      Resource  = [local.beta_table_arn]
      Condition = { "ForAnyValue:StringEquals" = { "dynamodb:EnclosingOperation" = ["TransactWriteItems", "TransactGetItems"] } }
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

  # Owner decision (oh-my-ai #475): the operator role alone may Scan and DeleteItem on the beta table. Its explicit Deny on
  # those two is lifted. Scan keeps one table-wide Allow (Owner decision, kept). DeleteItem is NOT table-wide: RPL-525 limits
  # it to the four operator prefixes (beta_allow_specs.operator, OperatorDeleteItemPrefixes) through LeadingKeys.
  # GetItem, PutItem and UpdateItem keep only their key-prefix conditioned statements (beta_allow_specs.operator): an
  # unconditioned Allow for them would widen access, because the existing boundary already allows those three.
  # Every other Deny stays for every role. The public beta roles (apply, invite_accept, signup_link) keep Scan and
  # DeleteItem denied by their explicit Deny. Effective rights are the AND with the beta boundary (dev-platform-beta-lambda).
  # The boundary now allows Scan and DeleteItem on the beta table (release-boundaries, RPL-525 A, applied 2026-12-16), so
  # the operator's table-wide Scan and four-prefix DeleteItem are effective.
  beta_operator_lifted_actions = ["dynamodb:Scan", "dynamodb:DeleteItem"]

  beta_operator_table_allow = [{
    Sid      = "OperatorTableScan"
    Effect   = "Allow"
    Action   = ["dynamodb:Scan"]
    Resource = [local.beta_table_arn]
  }]

  # RPL-523 B475-DM01 (effective rights, role policy AND beta boundary dev-platform-beta-lambda):
  # - GetItem, PutItem, UpdateItem: allowed only under the operator's key-prefix conditions, including inside a
  #   TransactWriteItems (the operator's deny for that value is removed). The boundary allows these three.
  # - TransactGetItems: still denied for the operator.
  # - Scan: table-wide Allow. The beta boundary now allows Scan on the beta table (release-boundaries, RPL-525 A, applied
  #   2026-12-16), so the operator's Scan is effective. The public roles stay denied by their explicit Deny.
  # - DeleteItem (RPL-525): Allow only on the four operator prefixes. The beta boundary now allows DeleteItem on the beta
  #   table (RPL-525 A, applied 2026-12-16), so operator delete (#475) is effective on those prefixes only. The public roles
  #   stay denied by their explicit Deny.
  # - ConditionCheckItem and TransactWriteItems: no Allow. TransactWriteItems is not an IAM action (see above). Do not add
  #   either Allow. A transaction that needs a condition check fails.
  # apply and signup_link keep both transaction values denied. invite_accept: see beta_deny_statements_invite_accept.
  # Transaction Deny with TransactGetItems only. Shared by the operator and invite_accept (RPL-529).
  beta_deny_transact_get_only = merge(local.beta_deny_statements[1], {
    Condition = { "ForAnyValue:StringEquals" = { "dynamodb:EnclosingOperation" = ["TransactGetItems"] } }
  })

  beta_deny_statements_operator = [
    merge(local.beta_deny_statements[0], {
      Action = [for a in local.beta_denied_data_actions : a if !contains(local.beta_operator_lifted_actions, a)]
    }),
    local.beta_deny_transact_get_only,
    local.beta_deny_statements[2],
  ]

  # RPL-529 (invite_accept, public beta): TransactWriteItems is no longer denied. It is effective only through this role's
  # prefix-scoped Allows: PutItem on BetaSignupTicket# and GetItem+UpdateItem on BetaApplication#. Both are inside the
  # transaction-capable Allows already in beta_allow_specs.invite_accept, so no new Allow is added. TransactGetItems stays
  # denied. No ConditionCheckItem or DeleteItem Allow exists, so a transaction that needs either fails.
  beta_deny_statements_invite_accept = [
    local.beta_deny_statements[0],
    local.beta_deny_transact_get_only,
    local.beta_deny_statements[2],
  ]

  beta_policies = { for k, fn in local.beta_functions : k => {
    Version = "2012-10-17"
    Statement = concat(
      [local.beta_log_statement[k]],
      local.beta_allow_statements[k],
      k == "operator" ? local.beta_ses_statements : [],
      k == "operator" ? local.beta_operator_table_allow : [],
      k == "operator" ? local.beta_deny_statements_operator : k == "invite_accept" ? local.beta_deny_statements_invite_accept : local.beta_deny_statements,
    )
  } }
}

# Roles are created only when beta_infra_enabled is true. The precondition makes a missing boundary fail the plan,
# instead of silently creating a role without a boundary.
resource "aws_iam_role" "beta_devai" {
  for_each             = local.beta_enabled_functions
  name                 = "${each.value}-exec"
  assume_role_policy   = local.u10_lambda_assume_role_json
  permissions_boundary = var.beta_permissions_boundary_arn
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.beta_permissions_boundary_arn != null
      error_message = "beta_permissions_boundary_arn is required when beta_infra_enabled is true."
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
