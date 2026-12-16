mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  beta_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda"
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

# DevAI MCP Private Beta (beta_infra_enabled). Plan only with the mock provider: no AWS calls, no apply.
# Policy JSON outputs are computed even when off, so the matrix runs below read them from the off-plan as well.

run "beta_off_by_default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_dynamodb_table.beta_devai) == 0 && length(aws_iam_role.beta_devai) == 0 && length(aws_iam_role_policy.beta_devai) == 0 && length(aws_cloudwatch_log_group.beta_devai) == 0
    error_message = "beta_infra_enabled defaults to false: no beta table, role, role policy or log group may be planned."
  }

  assert {
    condition     = output.beta_devai_table_name == null && length(output.beta_devai_role_arns) == 0 && length(output.beta_devai_policy_json) == 4
    error_message = "Off: no table name and no role ARNs. The four policy documents are still computed for review."
  }
}

run "beta_enabled_creates_one_table_and_four_roles" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = length(aws_dynamodb_table.beta_devai) == 1 && length(aws_iam_role.beta_devai) == 4 && length(aws_iam_role_policy.beta_devai) == 4 && length(aws_cloudwatch_log_group.beta_devai) == 4
    error_message = "Enabled: exactly 1 table, 4 roles, 4 role policies and 4 log groups."
  }

  assert {
    condition     = sort(keys(aws_iam_role.beta_devai)) == sort(["apply", "operator", "invite_accept", "signup_link"])
    error_message = "Role keys must be apply, operator, invite_accept, signup_link."
  }

  assert {
    condition     = aws_iam_role.beta_devai["apply"].name == "dev-platform-devai-beta-apply-exec" && aws_iam_role.beta_devai["operator"].name == "dev-platform-devai-beta-operator-exec" && aws_iam_role.beta_devai["invite_accept"].name == "dev-platform-devai-beta-invite-accept-exec" && aws_iam_role.beta_devai["signup_link"].name == "dev-platform-devai-beta-signup-link-exec"
    error_message = "Role names follow <env>-platform-devai-beta-<function>-exec (sibling U-10 naming)."
  }
}

run "beta_table_shape_matches_section_17_2_conventions" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = aws_dynamodb_table.beta_devai[0].name == "dev-platform-devai-beta" && aws_dynamodb_table.beta_devai[0].hash_key == "pk" && aws_dynamodb_table.beta_devai[0].range_key == null && length(aws_dynamodb_table.beta_devai[0].global_secondary_index) == 0
    error_message = "Beta table: name dev-platform-devai-beta, partition key pk only, no sort key, no GSI."
  }

  assert {
    condition     = length(aws_dynamodb_table.beta_devai[0].attribute) == 1 && alltrue([for a in aws_dynamodb_table.beta_devai[0].attribute : a.name == "pk" && a.type == "S"])
    error_message = "Only one key attribute: pk (S). No other attribute definitions."
  }

  assert {
    condition     = aws_dynamodb_table.beta_devai[0].billing_mode == "PAY_PER_REQUEST" && aws_dynamodb_table.beta_devai[0].on_demand_throughput[0].max_read_request_units == 100 && aws_dynamodb_table.beta_devai[0].on_demand_throughput[0].max_write_request_units == 20
    error_message = "PAY_PER_REQUEST with the M-14 on-demand caps (100 RRU, 20 WRU)."
  }

  assert {
    condition     = aws_dynamodb_table.beta_devai[0].ttl[0].attribute_name == "ttl" && aws_dynamodb_table.beta_devai[0].ttl[0].enabled == true
    error_message = "TTL attribute must be ttl and enabled."
  }

  assert {
    condition     = aws_dynamodb_table.beta_devai[0].point_in_time_recovery[0].enabled == true && aws_dynamodb_table.beta_devai[0].deletion_protection_enabled == true && length(aws_dynamodb_table.beta_devai[0].server_side_encryption) == 0
    error_message = "PITR and deletion protection on; no customer SSE block (AWS-owned key, DEC-117, as dynamodb-platform.tf)."
  }
}

run "beta_roles_boundary_and_trust" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = alltrue([for k, r in aws_iam_role.beta_devai : r.permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda"])
    error_message = "Every beta Lambda role must use the dev-platform-beta-lambda permissions boundary, not the shared dev-platform-lambda."
  }

  assert {
    condition     = alltrue([for k, r in aws_iam_role.beta_devai : jsondecode(r.assume_role_policy).Statement[0].Principal.Service == ["lambda.amazonaws.com"] && jsondecode(r.assume_role_policy).Statement[0].Action == ["sts:AssumeRole"]])
    error_message = "Every beta role must be assumable only by lambda.amazonaws.com."
  }
}

# Matrix: the exact set of (action, key prefix) pairs each role may use. Anything else is implicitly denied.
run "beta_allowed_action_and_prefix_matrix_per_role" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition = alltrue([for k, want in {
      # Evidence: oh-my-ai PR #452 (see the evidence table in the PR description). Every pair has a code call.
      apply = ["dynamodb:GetItem BetaApplication#*", "dynamodb:PutItem BetaApplication#*"]
      operator = [
        "dynamodb:GetItem BetaApplication#*", "dynamodb:UpdateItem BetaApplication#*",
        "dynamodb:PutItem BetaInviteToken#*",
        "dynamodb:GetItem BetaInviteSend#*", "dynamodb:PutItem BetaInviteSend#*", "dynamodb:UpdateItem BetaInviteSend#*",
        "dynamodb:PutItem BetaSignupTicket#*",
        "dynamodb:DeleteItem BetaApplication#*", "dynamodb:DeleteItem BetaInviteToken#*", "dynamodb:DeleteItem BetaSignupTicket#*", "dynamodb:DeleteItem BetaInviteSend#*",
      ]
      invite_accept = ["dynamodb:GetItem BetaInviteToken#*", "dynamodb:GetItem BetaApplication#*", "dynamodb:UpdateItem BetaApplication#*", "dynamodb:PutItem BetaSignupTicket#*"]
      signup_link   = ["dynamodb:GetItem BetaSignupTicket#*", "dynamodb:GetItem BetaApplication#*", "dynamodb:UpdateItem BetaApplication#*"]
    } : toset(flatten([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : [for a in try(s.Action, []) : [for p in try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"], []) : "${a} ${p}"] if s.Effect == "Allow" && startswith(a, "dynamodb:")]])) == toset(want)])
    error_message = "Allowed (action, prefix) pairs per role must equal the evidence matrix exactly (operator: DeleteItem only on the four RPL-525 prefixes; apply: no UpdateItem; operator: no PutItem on BetaApplication#; invite-accept: no PutItem on BetaApplication#; signup-link: no PutItem on BetaSignupTicket#)."
  }

  # RPL-525 F87-m02: exact comparison of every rendered Allow (action | resource | condition) per role, as a sorted multiset.
  # Catches wildcard or missing prefixes, unconditioned Allows, missing Null guards and extra statements.
  # Row = [role, actions, resource, prefixes]. An empty prefix list means no Condition key at all. A non-empty list is one
  # statement with LeadingKeys ForAllValues:StringLike plus the Null guard.
  assert {
    condition = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : sort(flatten([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Effect == "Allow" ? [for a in s.Action : "${a}|${join(",", s.Resource)}|${jsonencode(try(s.Condition, {}))}"] : []])) == sort(flatten([for r in [
      ["apply", ["dynamodb:GetItem", "dynamodb:PutItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaApplication#*"]],
      ["apply", ["logs:CreateLogStream", "logs:PutLogEvents"], "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-devai-beta-apply:*", []],
      ["operator", ["dynamodb:GetItem", "dynamodb:UpdateItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaApplication#*"]],
      ["operator", ["dynamodb:PutItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaInviteToken#*"]],
      ["operator", ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaInviteSend#*"]],
      ["operator", ["dynamodb:PutItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaSignupTicket#*"]],
      ["operator", ["dynamodb:DeleteItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaApplication#*", "BetaInviteToken#*", "BetaSignupTicket#*", "BetaInviteSend#*"]],
      ["operator", ["dynamodb:Scan"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", []],
      ["operator", ["logs:CreateLogStream", "logs:PutLogEvents"], "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-devai-beta-operator:*", []],
      ["invite_accept", ["dynamodb:GetItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaInviteToken#*"]],
      ["invite_accept", ["dynamodb:GetItem", "dynamodb:UpdateItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaApplication#*"]],
      ["invite_accept", ["dynamodb:PutItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaSignupTicket#*"]],
      ["invite_accept", ["logs:CreateLogStream", "logs:PutLogEvents"], "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-devai-beta-invite-accept:*", []],
      ["signup_link", ["dynamodb:GetItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaSignupTicket#*"]],
      ["signup_link", ["dynamodb:GetItem", "dynamodb:UpdateItem"], "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta", ["BetaApplication#*"]],
      ["signup_link", ["logs:CreateLogStream", "logs:PutLogEvents"], "arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-devai-beta-signup-link:*", []],
    ] : r[0] == k ? [for a in r[1] : "${a}|${r[2]}|${length(r[3]) == 0 ? "{}" : jsonencode({ "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = r[3] }, Null = { "dynamodb:LeadingKeys" = "false" } })}"] : []]))])
    error_message = "RPL-525 F87-m02: rendered Allow statements (action, resource, condition) per role must equal the expected set exactly. Extra, missing, wildcard or unconditioned Allows fail."
  }

  assert {
    condition     = !strcontains(output.beta_devai_policy_json["apply"], "BetaInviteToken") && !strcontains(output.beta_devai_policy_json["apply"], "BetaInviteSend") && !strcontains(output.beta_devai_policy_json["apply"], "BetaSignupTicket")
    error_message = "Counterexample: beta-apply has no access to BetaInviteToken#, BetaInviteSend# or BetaSignupTicket#."
  }

  assert {
    condition     = !contains(flatten([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : [for a in try(s.Action, []) : "${a} ${try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"][0], "")}" if s.Effect == "Allow"]]), "dynamodb:PutItem BetaApplication#*")
    error_message = "Counterexample: invite-accept cannot PutItem BetaApplication#."
  }

  assert {
    condition     = !strcontains(output.beta_devai_policy_json["signup_link"], "BetaInviteToken") && !strcontains(output.beta_devai_policy_json["signup_link"], "BetaInviteSend")
    error_message = "signup-link has no access to invite tokens or invite sends."
  }
}

run "beta_denies_present_in_every_role" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : alltrue([for a in [
      "dynamodb:Query", "dynamodb:BatchGetItem", "dynamodb:BatchWriteItem",
      "dynamodb:PartiQLSelect", "dynamodb:PartiQLInsert", "dynamodb:PartiQLUpdate", "dynamodb:PartiQLDelete",
    ] : contains(flatten([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Action if s.Effect == "Deny"]), a)])])
    error_message = "Every beta role must explicitly deny Query, BatchGetItem, BatchWriteItem and the four PartiQL actions (real IAM names)."
  }

  # Owner decision (#475): Scan and DeleteItem are denied for the public beta roles only. The operator Deny is lifted.
  assert {
    condition     = alltrue([for k in ["apply", "invite_accept", "signup_link"] : alltrue([for a in ["dynamodb:DeleteItem", "dynamodb:Scan"] : contains(flatten([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Action if s.Effect == "Deny"]), a)])])
    error_message = "Public beta roles (apply, invite_accept, signup_link) must keep Scan and DeleteItem denied."
  }

  assert {
    # Scoped to DenyForbiddenDataActions. DenyTransactionalItemCalls (transaction-only) keeps DeleteItem by design.
    condition     = alltrue([for a in ["dynamodb:DeleteItem", "dynamodb:Scan"] : !contains(flatten([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s.Action if s.Effect == "Deny" && s.Sid == "DenyForbiddenDataActions"]), a)])
    error_message = "Operator role: the explicit Deny on Scan and DeleteItem is lifted (Owner decision #475)."
  }

  # RPL-523 INF85-m01 / RPL-525: the table-wide statement carries Scan only. DeleteItem is key-prefix conditioned. GetItem,
  # PutItem and UpdateItem stay under their key-prefix conditions (OperatorApplicationGetUpdate, OperatorInviteTokenPut, ...).
  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Sid == "OperatorTableScan" && s.Effect == "Allow" && jsonencode(s.Action) == jsonencode(["dynamodb:Scan"]) && !contains(keys(s), "Condition")]) == 1
    error_message = "Operator table-wide Allow must be exactly Scan, with no key condition (Owner decision kept; RPL-525 moved DeleteItem out of it)."
  }

  # RPL-525: DeleteItem is allowed only through one LeadingKeys-conditioned statement with exactly the four operator prefixes.
  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:DeleteItem")]) == 1 && alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : jsonencode(s.Action) == jsonencode(["dynamodb:DeleteItem"]) && jsonencode(sort(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"])) == jsonencode(sort(["BetaApplication#*", "BetaInviteToken#*", "BetaSignupTicket#*", "BetaInviteSend#*"])) && jsonencode(keys(s.Condition)) == jsonencode(["ForAllValues:StringLike", "Null"]) if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:DeleteItem")])
    error_message = "RPL-525: operator DeleteItem must be one Allow, conditioned on LeadingKeys with exactly BetaApplication#*, BetaInviteToken#*, BetaSignupTicket#*, BetaInviteSend#* (plus the Null guard)."
  }

  # RPL-525: public beta roles have no DeleteItem Allow at all (none of apply, invite_accept, signup_link).
  assert {
    condition     = !anytrue([for k in ["apply", "invite_accept", "signup_link"] : anytrue([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:DeleteItem")])])
    error_message = "RPL-525: apply, invite_accept and signup_link must not Allow DeleteItem."
  }

  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Effect == "Allow" && !contains(keys(s), "Condition") && length(setintersection(toset(s.Action), toset(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]))) > 0]) == 0
    error_message = "Operator: GetItem, PutItem and UpdateItem may appear only under a key-prefix condition, never in an unconditioned Allow (RPL-523 INF85-m01)."
  }

  # RPL-523 B475-DM01: the operator may run TransactWriteItems. Only the operator's deny list for TransactWriteItems is removed;
  # TransactGetItems stays denied, and the item Allows stay prefix-scoped. Public beta roles keep both values denied.
  assert {
    condition     = alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s.Sid == "DenyTransactionalItemCalls" ? jsonencode(sort(s.Condition["ForAnyValue:StringEquals"]["dynamodb:EnclosingOperation"])) == jsonencode(["TransactGetItems"]) : true]) && length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Sid == "DenyTransactionalItemCalls"]) == 1
    error_message = "Operator DenyTransactionalItemCalls must deny only EnclosingOperation TransactGetItems; TransactWriteItems is lifted (RPL-523 B475-DM01)."
  }

  # RPL-523 D85-M01: the operator policy must not Allow ConditionCheckItem (no transaction condition-check right is granted).
  assert {
    condition     = !anytrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s.Effect == "Allow" && anytrue([for a in try(s.Action, []) : a == "dynamodb:ConditionCheckItem" || a == "dynamodb:TransactWriteItems"])])
    error_message = "Operator role must not Allow ConditionCheckItem or TransactWriteItems (RPL-523 D85-M01)."
  }

  # RPL-529: invite_accept is excluded here. Its TransactWriteItems deny is lifted (see beta_invite_accept_transaction_write_scoped).
  assert {
    condition     = alltrue([for k in ["apply", "signup_link"] : alltrue([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Sid == "DenyTransactionalItemCalls" ? jsonencode(sort(s.Condition["ForAnyValue:StringEquals"]["dynamodb:EnclosingOperation"])) == jsonencode(["TransactGetItems", "TransactWriteItems"]) : true])])
    error_message = "apply and signup_link must keep DenyTransactionalItemCalls for both TransactWriteItems and TransactGetItems (RPL-523 B475-DM01, RPL-529)."
  }

  # RPL-523 INF85-m01 / 85-03: the original key-prefix scoped GetItem, PutItem and UpdateItem statements stay as they were:
  # GetItem in 2 statements (OperatorApplicationGetUpdate, OperatorInviteSendGetPutUpdate), PutItem in 3, each with LeadingKeys.
  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Effect == "Allow" && contains(s.Action, "dynamodb:GetItem") && contains(keys(s), "Condition") && can(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"])]) == 2 && length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if s.Effect == "Allow" && contains(s.Action, "dynamodb:PutItem") && contains(keys(s), "Condition") && can(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"])]) == 3
    error_message = "Operator GetItem (2 statements) and PutItem (3 statements) must keep their key-prefix (LeadingKeys) conditions (RPL-523 INF85-m01 / 85-03)."
  }

  assert {
    condition     = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : length([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s if s.Effect == "Deny" && try(contains(s.NotResource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta"), false) && contains(s.Action, "dynamodb:*")]) == 1])
    error_message = "Every beta role must deny all dynamodb actions on any resource other than the beta table (NotResource)."
  }
}

# No beta role uses a transaction (PR #452 makes none). Transactions are authorized per item action, so the transactional
# calls are denied by DenyTransactionalItemCalls, and no Allow may grant a transaction-related action or ConditionCheckItem.
run "beta_no_transaction_path_and_no_non_iam_action_names" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : !anytrue([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Effect == "Allow" && anytrue([for a in try(s.Action, []) : contains(["dynamodb:ConditionCheckItem", "dynamodb:TransactWriteItems", "dynamodb:TransactGetItems", "dynamodb:ExecuteStatement", "dynamodb:BatchExecuteStatement", "dynamodb:ExecuteTransaction"], a) || startswith(a, "dynamodb:PartiQL")])])])
    error_message = "No beta role may Allow ConditionCheckItem, a transaction action, or a PartiQL action (none is used by PR #452)."
  }

  assert {
    condition     = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : anytrue([for s in jsondecode(output.beta_devai_policy_json[k]).Statement : s.Sid == "DenyTransactionalItemCalls" && s.Effect == "Deny" && contains(s.Action, "dynamodb:PutItem") && contains(s.Action, "dynamodb:UpdateItem") && try(contains(keys(s.Condition["ForAnyValue:StringEquals"]), "dynamodb:EnclosingOperation"), false)])])
    error_message = "Every beta role must deny item actions inside TransactWriteItems or TransactGetItems (EnclosingOperation)."
  }

  assert {
    condition     = alltrue([for k in ["apply", "operator", "invite_accept", "signup_link"] : !strcontains(output.beta_devai_policy_json[k], "\"dynamodb:TransactWriteItems\"") && !strcontains(output.beta_devai_policy_json[k], "\"dynamodb:ExecuteStatement\"")])
    error_message = "TransactWriteItems and ExecuteStatement are not IAM actions: a Deny on them matches nothing. Use the item actions with EnclosingOperation and the PartiQL* actions."
  }
}

# RPL-529: invite_accept may run TransactWriteItems only through its own prefix-scoped Put (BetaSignupTicket#) and Update
# (BetaApplication#). DynamoDB authorizes transaction items per item action, so no transaction-specific Allow is added.
# TransactGetItems stays denied, and no wildcard action or wildcard key prefix exists in any beta role.
run "beta_invite_accept_transaction_write_scoped" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : s if s.Sid == "DenyTransactionalItemCalls"]) == 1 && alltrue([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : s.Sid == "DenyTransactionalItemCalls" ? jsonencode(sort(s.Condition["ForAnyValue:StringEquals"]["dynamodb:EnclosingOperation"])) == jsonencode(["TransactGetItems"]) : true])
    error_message = "invite_accept DenyTransactionalItemCalls must deny only EnclosingOperation TransactGetItems; TransactWriteItems is lifted (RPL-529)."
  }

  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : s if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:PutItem")]) == 1 && alltrue([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : jsonencode(s.Action) == jsonencode(["dynamodb:PutItem"]) && jsonencode(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"]) == jsonencode(["BetaSignupTicket#*"]) if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:PutItem")])
    error_message = "invite_accept: the only PutItem Allow is exactly PutItem on BetaSignupTicket#* (RPL-529)."
  }

  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : s if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:UpdateItem")]) == 1 && alltrue([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : jsonencode(sort(s.Action)) == jsonencode(["dynamodb:GetItem", "dynamodb:UpdateItem"]) && jsonencode(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"]) == jsonencode(["BetaApplication#*"]) if s.Effect == "Allow" && contains(try(s.Action, []), "dynamodb:UpdateItem")])
    error_message = "invite_accept: the only UpdateItem Allow is GetItem and UpdateItem on BetaApplication#* (RPL-529)."
  }

  assert {
    condition     = alltrue([for k, p in output.beta_devai_policy_json : !anytrue([for s in jsondecode(p).Statement : s.Effect == "Allow" && anytrue([for a in try(s.Action, []) : can(regex("dynamodb:\\*", a)) || a == "*"])]) && !anytrue([for s in jsondecode(p).Statement : s.Effect == "Allow" && contains(try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"], []), "*")])])
    error_message = "No beta role may Allow dynamodb:* or any action '*', or use a bare '*' key prefix (RPL-529)."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(output.beta_devai_policy_json["invite_accept"]).Statement : s.Effect == "Allow" && anytrue([for a in try(s.Action, []) : a == "dynamodb:DeleteItem" || a == "dynamodb:ConditionCheckItem" || a == "dynamodb:TransactWriteItems"])])
    error_message = "invite_accept must not Allow DeleteItem, ConditionCheckItem or TransactWriteItems (RPL-529)."
  }
}

run "beta_policies_never_reference_other_platform_tables" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = alltrue([for k, p in output.beta_devai_policy_json : !strcontains(p, "oauth-state") && !strcontains(p, "account-status") && !strcontains(p, "snapshot-session-revocation") && !strcontains(p, "identity-handoff")])
    error_message = "No beta policy may reference the oauth-state, account-status, snapshot-session-revocation or identity-handoff table ARNs."
  }

  assert {
    condition     = alltrue([for k, p in output.beta_devai_policy_json : alltrue([for s in jsondecode(p).Statement : s.Sid == "OwnLogGroupWrite" || s.Sid == "SesSendFromOneIdentity" || s.Sid == "DenyForbiddenDataActions" || s.Sid == "DenyAllOtherTables" || try(contains(s.Resource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-devai-beta"), false)])])
    error_message = "Every Allow statement must be scoped to the beta table only (or to the own log group)."
  }
}

run "beta_log_groups_scoped_to_own_function" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition = alltrue([for k, fn in {
      apply         = "dev-platform-devai-beta-apply"
      operator      = "dev-platform-devai-beta-operator"
      invite_accept = "dev-platform-devai-beta-invite-accept"
      signup_link   = "dev-platform-devai-beta-signup-link"
    } : jsondecode(output.beta_devai_policy_json[k]).Statement[0].Resource == ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/${fn}:*"] && jsondecode(output.beta_devai_policy_json[k]).Statement[0].Action == ["logs:CreateLogStream", "logs:PutLogEvents"]])
    error_message = "Each role: CreateLogStream and PutLogEvents only, on its own /aws/lambda/<function>:* group."
  }
}

run "beta_ses_absent_when_identity_empty" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = alltrue([for k, p in output.beta_devai_policy_json : !strcontains(p, "\"ses:")])
    error_message = "beta_ses_identity_arn defaults to empty: no SES statement in any beta role."
  }
}

run "beta_ses_scoped_to_one_identity_and_from_address" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    beta_ses_identity_arn           = "arn:aws:ses:ap-northeast-2:111122223333:identity/example.com"
    beta_ses_configuration_set_arn  = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/dev-platform-beta-invite"
    beta_ses_from_address           = "beta-noreply@example.com"
  }

  assert {
    condition     = length([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s if startswith(try(s.Action[0], ""), "ses:")]) == 1
    error_message = "Operator role: exactly one SES statement when the identity is set."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : s.Resource == ["arn:aws:ses:ap-northeast-2:111122223333:identity/example.com", "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/dev-platform-beta-invite"] && s.Condition.StringEquals["ses:FromAddress"] == "beta-noreply@example.com" && s.Action == ["ses:SendEmail", "ses:SendRawEmail"] if startswith(try(s.Action[0], ""), "ses:")])
    error_message = "SES statement: SendEmail and SendRawEmail only, on the identity ARN and its configuration set ARN, with ses:FromAddress pinned."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : alltrue([for r in s.Resource : r != "*" && !strcontains(r, "*")]) && alltrue([for a in s.Action : a != "*" && !endswith(a, ":*")]) if startswith(try(s.Action[0], ""), "ses:")])
    error_message = "SES statement must have no wildcard resource and no wildcard action (no ses:* and no Resource *)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : !contains(s.Resource, "*") if startswith(try(s.Action[0], ""), "ses:")]) && alltrue([for s in jsondecode(output.beta_devai_policy_json["operator"]).Statement : !contains(try(s.Action, []), "ses:*") if startswith(try(s.Action[0], ""), "ses:")])
    error_message = "Operator SES statement must not use ses:* or a * resource."
  }

  assert {
    condition     = alltrue([for k in ["apply", "invite_accept", "signup_link"] : !strcontains(output.beta_devai_policy_json[k], "\"ses:")])
    error_message = "SES is only granted to the operator role."
  }
}

run "beta_ses_identity_requires_from_address" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    beta_ses_identity_arn           = "arn:aws:ses:ap-northeast-2:111122223333:identity/example.com"
    beta_ses_from_address           = ""
  }

  expect_failures = [var.beta_ses_configuration_set_arn]
}

run "beta_ses_identity_requires_configuration_set" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
    beta_ses_identity_arn           = "arn:aws:ses:ap-northeast-2:111122223333:identity/example.com"
    beta_ses_from_address           = "beta-noreply@example.com"
    beta_ses_configuration_set_arn  = ""
  }

  expect_failures = [var.beta_ses_configuration_set_arn]
}

run "beta_ses_configuration_set_rejects_wildcard" {
  command = plan

  variables {
    beta_ses_configuration_set_arn = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/*"
  }

  expect_failures = [var.beta_ses_configuration_set_arn]
}

run "beta_ses_identity_rejects_wildcard" {
  command = plan

  variables {
    beta_ses_identity_arn = "arn:aws:ses:ap-northeast-2:111122223333:identity/*"
  }

  # Only the invalid input is reported: a validation that references an invalid variable is not evaluated.
  expect_failures = [var.beta_ses_identity_arn]
}

run "beta_ses_inputs_must_share_account_and_region" {
  command = plan

  variables {
    beta_ses_identity_arn          = "arn:aws:ses:ap-northeast-2:999999999999:identity/example.com"
    beta_ses_configuration_set_arn = "arn:aws:ses:ap-northeast-2:111122223333:configuration-set/dev-platform-beta-invite"
    beta_ses_from_address          = "beta-noreply@example.com"
  }

  expect_failures = [var.beta_ses_configuration_set_arn]
}

run "beta_ses_from_address_rejects_wildcard" {
  command = plan

  variables {
    beta_ses_from_address = "*@example.com"
  }

  expect_failures = [var.beta_ses_from_address]
}

run "beta_roles_isolated_from_shared_boundary" {
  command = plan

  variables {
    beta_infra_enabled              = true
    lambda_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }

  assert {
    condition     = alltrue([for k, r in aws_iam_role.beta_devai : r.permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda" && r.permissions_boundary != "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"])
    error_message = "Beta roles must use only the beta boundary, even when the shared lambda boundary input is set."
  }
}

run "beta_enabled_requires_beta_boundary" {
  command = plan

  variables {
    beta_infra_enabled            = true
    beta_permissions_boundary_arn = null
  }

  expect_failures = [aws_iam_role.beta_devai]
}
