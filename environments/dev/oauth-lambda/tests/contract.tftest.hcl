mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/dev-platform-oauth-exec" }
  }
}

variables {
  aws_region     = "ap-northeast-2"
  aws_account_id = "111122223333"
}

run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.oauth) == 0 && length(aws_iam_role_policy.logs) == 0 && length(aws_iam_role_policy.state_items) == 0 && length(aws_iam_role_policy.consent_items) == 0 && length(aws_iam_role_policy.state_indexes) == 0 && length(aws_iam_role_policy.account_status) == 0 && length(aws_iam_role_policy.handoff) == 0 && length(aws_iam_role_policy.ssm) == 0 && length(aws_iam_role_policy.kms) == 0 && length(aws_dynamodb_table.oauth_state) == 0 && length(aws_dynamodb_table.consent) == 0
    error_message = "With oauth_lambda_enabled = false (default) this root must create nothing."
  }
}

run "enabled_role_contract" {
  command = plan

  variables {
    oauth_lambda_enabled          = true
    oauth_provider_jwk_param_name = "/ranikun/dev/oauth/provider-jwk"
    oauth_cookie_keys_param_name  = "/ranikun/dev/oauth/cookie-keys"
  }

  assert {
    condition     = aws_iam_role.oauth[0].name == "dev-platform-oauth-exec" && aws_iam_role.oauth[0].tags.RanikunRuntime == "password-dev"
    error_message = "Role name and owner tag are pinned by oauth-lambda-deploy.sh."
  }
  assert {
    condition     = length(aws_iam_role_policy.kms) == 0 && length(aws_dynamodb_table.oauth_state) == 0
    error_message = "KMS grant and tables stay off unless configured."
  }
}

run "enabled_without_ssm_names_fails" {
  command = plan

  variables {
    oauth_lambda_enabled = true
  }
  expect_failures = [aws_iam_role.oauth]
}

run "same_ssm_parameter_for_both_fails" {
  command = plan

  variables {
    oauth_lambda_enabled          = true
    oauth_provider_jwk_param_name = "/x/same"
    oauth_cookie_keys_param_name  = "/x/same"
  }
  expect_failures = [aws_iam_role.oauth]
}

run "ssm_name_with_wildcard_rejected" {
  command = plan

  variables {
    oauth_provider_jwk_param_name = "/x/*"
  }
  expect_failures = [var.oauth_provider_jwk_param_name]
}

run "state_table_shape" {
  command = plan

  variables {
    create_oauth_state_table = true
  }

  assert {
    condition     = aws_dynamodb_table.oauth_state[0].name == "dev-platform-oauth-state" && aws_dynamodb_table.oauth_state[0].hash_key == "pk" && aws_dynamodb_table.oauth_state[0].range_key == null
    error_message = "State table is keyed by pk only."
  }
  assert {
    condition     = aws_dynamodb_table.oauth_state[0].deletion_protection_enabled == true && aws_dynamodb_table.oauth_state[0].point_in_time_recovery[0].enabled == true && aws_dynamodb_table.oauth_state[0].ttl[0].attribute_name == "ttl" && aws_dynamodb_table.oauth_state[0].server_side_encryption[0].enabled == true
    error_message = "State table needs deletion protection, PITR, TTL on ttl and SSE."
  }
  assert {
    condition     = toset([for g in aws_dynamodb_table.oauth_state[0].global_secondary_index : g.name]) == toset(["grantId-index", "uid-index"])
    error_message = "Exactly grantId-index and uid-index. userCode-index and revoke-retry-index are out of scope."
  }
}

run "table_survives_role_switch_off" {
  command = plan

  variables {
    oauth_lambda_enabled     = false
    create_oauth_state_table = true
  }

  assert {
    condition     = length(aws_dynamodb_table.oauth_state) == 1 && length(aws_iam_role.oauth) == 0
    error_message = "The state table must not depend on the role switch, so rollback never plans its destruction."
  }
}

run "consent_table_requires_split_name" {
  command = plan

  variables {
    create_consent_table = true
  }
  expect_failures = [aws_dynamodb_table.consent]
}

run "consent_table_split" {
  command = plan

  variables {
    consent_table_name   = "dev-platform-oauth-consent"
    create_consent_table = true
  }

  assert {
    condition     = length(aws_dynamodb_table.consent) == 1 && aws_dynamodb_table.consent[0].name == "dev-platform-oauth-consent" && length(aws_dynamodb_table.consent[0].global_secondary_index) == 0
    error_message = "A split consent table has the same key shape and no index."
  }
}

run "iam_least_privilege" {
  command = plan

  variables {
    ssm_kms_key_arn               = "arn:aws:kms:ap-northeast-2:111122223333:key/11111111-2222-3333-4444-555555555555"
    oauth_provider_jwk_param_name = "/ranikun/dev/oauth/provider-jwk"
    oauth_cookie_keys_param_name  = "/ranikun/dev/oauth/cookie-keys"
  }

  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.logs, data.aws_iam_policy_document.state_items, data.aws_iam_policy_document.consent_items,
        data.aws_iam_policy_document.state_indexes, data.aws_iam_policy_document.account_status, data.aws_iam_policy_document.handoff,
        data.aws_iam_policy_document.ssm, data.aws_iam_policy_document.kms,
      ] : alltrue([for st in d.statement : alltrue([for a in st.actions : !contains(["dynamodb:Scan", "dynamodb:BatchWriteItem", "dynamodb:BatchGetItem", "dynamodb:TransactWriteItems", "kms:Sign", "kms:Encrypt"], a) && !endswith(a, ":*") && a != "*"])])
    ])
    error_message = "No Scan, Batch, wildcard action, kms:Sign or kms:Encrypt anywhere. TransactWriteItems is not an IAM action."
  }
  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.state_items, data.aws_iam_policy_document.consent_items, data.aws_iam_policy_document.state_indexes,
        data.aws_iam_policy_document.account_status, data.aws_iam_policy_document.handoff, data.aws_iam_policy_document.ssm, data.aws_iam_policy_document.kms,
      ] : alltrue([for st in d.statement : alltrue([for r in st.resources : !strcontains(r, "*")])])
    ])
    error_message = "Only the log stream resource may contain a wildcard; every other resource is exact."
  }
  assert {
    condition     = alltrue([for st in data.aws_iam_policy_document.logs.statement : alltrue([for r in st.resources : endswith(r, ":log-group:/aws/lambda/dev-platform-oauth:*")])])
    error_message = "Log permissions must be limited to the function's own log group."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.state_items.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:ConditionCheckItem"])]
    error_message = "State items: exactly Get, Put, Update, Delete, ConditionCheck."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.consent_items.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"])]
    error_message = "Consent items: exactly Get, Update, ConditionCheck (the code sends no Put or Delete)."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.state_indexes.statement : toset(st.actions)] == [toset(["dynamodb:Query"])] && toset(flatten([for st in data.aws_iam_policy_document.state_indexes.statement : st.resources])) == toset(["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-oauth-state/index/grantId-index", "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-oauth-state/index/uid-index"])
    error_message = "Query only on grantId-index and uid-index. userCode-index is excluded."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.account_status.statement : toset(st.actions)] == [toset(["dynamodb:GetItem", "dynamodb:ConditionCheckItem"])]
    error_message = "Account status is read and ConditionCheck only: no write."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.handoff.statement : toset(st.actions)] == [toset(["dynamodb:UpdateItem"])]
    error_message = "Handoff table: UpdateItem only (Identity owns the write)."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.ssm.statement : toset(st.actions)] == [toset(["ssm:GetParameter"])] && toset(flatten([for st in data.aws_iam_policy_document.ssm.statement : st.resources])) == toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/oauth/provider-jwk", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/ranikun/dev/oauth/cookie-keys"])
    error_message = "SSM: GetParameter on exactly the two named parameters."
  }
  assert {
    condition     = [for st in data.aws_iam_policy_document.kms.statement : toset(st.actions)] == [toset(["kms:Decrypt"])] && alltrue([for st in data.aws_iam_policy_document.kms.statement : length(st.condition) == 1])
    error_message = "KMS: Decrypt only, with the ViaService condition."
  }
}

run "prefix_lists_exclude_login_once_and_split_tables" {
  command = plan

  assert {
    condition = alltrue([
      for st in concat(data.aws_iam_policy_document.state_items.statement, data.aws_iam_policy_document.consent_items.statement) :
      alltrue([for c in st.condition : !contains(c.values, "LoginOnce#*")])
    ])
    error_message = "LoginOnce# was removed by DEC-168. No permission may name it."
  }
  assert {
    condition     = alltrue([for st in data.aws_iam_policy_document.state_items.statement : alltrue([for c in st.condition : alltrue([for v in c.values : !contains(["Consent#*", "AuthTx#*", "ClientEpoch#*"], v)])])])
    error_message = "Consent prefixes must not get Put or Delete through the state statement."
  }
  assert {
    condition     = alltrue([for st in data.aws_iam_policy_document.state_items.statement : alltrue([for c in st.condition : length(c.values) == 11])]) && alltrue([for st in data.aws_iam_policy_document.consent_items.statement : alltrue([for c in st.condition : length(c.values) == 3])])
    error_message = "11 state prefixes and 3 consent prefixes (OAUTH-LAMBDA.md A-1)."
  }
}

run "no_identity_table_reference" {
  command = plan

  variables {
    oauth_lambda_enabled          = true
    oauth_provider_jwk_param_name = "/a/jwk"
    oauth_cookie_keys_param_name  = "/a/cookie"
  }

  assert {
    condition = alltrue([
      for d in [
        data.aws_iam_policy_document.state_items, data.aws_iam_policy_document.consent_items, data.aws_iam_policy_document.account_status,
        data.aws_iam_policy_document.handoff, data.aws_iam_policy_document.state_indexes,
      ] : alltrue([for st in d.statement : alltrue([for r in st.resources : !strcontains(r, "identity") || strcontains(r, "dev-platform-identity-handoff")])])
    ])
    error_message = "The only identity-named table this role may touch is the handoff table, and only for UpdateItem."
  }
}
