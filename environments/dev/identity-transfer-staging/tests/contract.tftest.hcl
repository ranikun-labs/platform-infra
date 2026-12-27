# RPL-565 rehearsal contract. Mocked provider, plan only: no AWS call, no state, no backend.
mock_provider "aws" {}

variables {
  aws_account_id = "111122223333"
  aws_region     = "ap-northeast-2"
}

run "disabled_plans_zero_resources" {
  command = plan

  # Full inputs with the switch left at its default: the switch alone must keep everything off.
  variables {
    rehearsal_number         = "1234"
    operator_role_arn        = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }

  assert {
    condition     = length(aws_dynamodb_table.identity) == 0 && length(aws_dynamodb_table.account_status) == 0 && length(aws_dynamodb_table.transfer_run) == 0
    error_message = "With the default switch (off) the tables must not be planned."
  }
  assert {
    condition     = length(aws_iam_role.load) == 0 && length(aws_iam_role.rollback) == 0 && length(aws_iam_role_policy.load) == 0 && length(aws_iam_role_policy.rollback) == 0
    error_message = "With the default switch (off) the roles and role policies must not be planned."
  }
}

run "disabled_without_inputs_plans_zero" {
  command = plan

  assert {
    condition     = length(aws_dynamodb_table.identity) == 0 && length(aws_iam_role.load) == 0 && length(aws_iam_role_policy.rollback) == 0
    error_message = "Switch off with no inputs must plan zero resources."
  }
}

run "enabled_missing_boundary_fails" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "7"
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = null
  }
  expect_failures = [output.rehearsal_inputs_complete]
}

run "enabled_missing_number_fails" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = null
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [output.rehearsal_inputs_complete]
}

run "enabled_missing_operator_fails" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "7"
    operator_role_arn                 = null
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [output.rehearsal_inputs_complete]
}

run "enabled_contract" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "1234"
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }

  # Names come from the number only.
  assert {
    condition = (
      aws_dynamodb_table.identity[0].name == "dev-identity-stg-1234-identity" &&
      aws_dynamodb_table.account_status[0].name == "dev-identity-stg-1234-account-status" &&
      aws_dynamodb_table.transfer_run[0].name == "dev-identity-stg-1234-transfer-run" &&
      aws_iam_role.load[0].name == "dev-identity-stg-1234-transfer-load" &&
      aws_iam_role.rollback[0].name == "dev-identity-stg-1234-transfer-rollback"
    )
    error_message = "Table and role names must be built from the rehearsal number only."
  }

  # Keys match the tool's own key names (identity: pk, sk; account-status: accountId; transfer-run: pk, sk).
  assert {
    condition     = aws_dynamodb_table.identity[0].hash_key == "pk" && aws_dynamodb_table.identity[0].range_key == "sk" && aws_dynamodb_table.transfer_run[0].hash_key == "pk" && aws_dynamodb_table.transfer_run[0].range_key == "sk"
    error_message = "identity and transfer-run keys must be pk (hash) and sk (range)."
  }
  assert {
    condition     = aws_dynamodb_table.account_status[0].hash_key == "accountId" && aws_dynamodb_table.account_status[0].range_key == null
    error_message = "account-status key must be accountId (hash) with no range key."
  }

  # TTL: identity only. transfer-run must have no TTL.
  assert {
    condition     = aws_dynamodb_table.identity[0].ttl[0].enabled == true && aws_dynamodb_table.identity[0].ttl[0].attribute_name == "ttl"
    error_message = "The identity table keeps TTL on the ttl attribute."
  }
  assert {
    condition     = length(aws_dynamodb_table.transfer_run[0].ttl) == 0 && length(aws_dynamodb_table.account_status[0].ttl) == 0
    error_message = "transfer-run and account-status must have no TTL."
  }

  # Deletion protection and PITR are off for all three rehearsal tables.
  assert {
    condition = (
      aws_dynamodb_table.identity[0].deletion_protection_enabled == false &&
      aws_dynamodb_table.account_status[0].deletion_protection_enabled == false &&
      aws_dynamodb_table.transfer_run[0].deletion_protection_enabled == false
    )
    error_message = "Deletion protection must be off on all rehearsal tables."
  }
  assert {
    condition = (
      aws_dynamodb_table.identity[0].point_in_time_recovery[0].enabled == false &&
      aws_dynamodb_table.account_status[0].point_in_time_recovery[0].enabled == false &&
      aws_dynamodb_table.transfer_run[0].point_in_time_recovery[0].enabled == false
    )
    error_message = "PITR must be off on all rehearsal tables."
  }

  # Ceiling on account-status (read 100, write 20). Encryption on the identity table.
  assert {
    condition     = aws_dynamodb_table.account_status[0].on_demand_throughput[0].max_read_request_units == 100 && aws_dynamodb_table.account_status[0].on_demand_throughput[0].max_write_request_units == 20
    error_message = "account-status on-demand ceiling must be read 100 and write 20."
  }
  assert {
    condition     = aws_dynamodb_table.identity[0].server_side_encryption[0].enabled == true
    error_message = "The identity table must be encrypted."
  }

  # Tags on every table and role.
  assert {
    condition = alltrue([
      aws_dynamodb_table.identity[0].tags.Rehearsal == "1234",
      aws_dynamodb_table.account_status[0].tags.Rehearsal == "1234",
      aws_dynamodb_table.transfer_run[0].tags.Rehearsal == "1234",
      aws_iam_role.load[0].tags.Rehearsal == "1234",
      aws_iam_role.rollback[0].tags.Rehearsal == "1234",
      aws_iam_role.load[0].tags.DataClass == "synthetic",
      aws_iam_role.rollback[0].tags.Ticket == "RPL-565",
    ])
    error_message = "Rehearsal, DataClass and Ticket tags must be set on tables and roles."
  }

  # Trust: exactly the one operator role ARN, one hour session, boundary required.
  assert {
    condition = alltrue([
      aws_iam_role.load[0].max_session_duration == 3600,
      aws_iam_role.rollback[0].max_session_duration == 3600,
      aws_iam_role.load[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer",
      aws_iam_role.rollback[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer",
    ])
    error_message = "Both roles need a one-hour session and the boundary ARN."
  }
  assert {
    condition = alltrue([
      length(jsondecode(aws_iam_role.load[0].assume_role_policy).Statement) == 1,
      jsondecode(aws_iam_role.load[0].assume_role_policy).Statement[0].Principal.AWS == "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000",
      jsondecode(aws_iam_role.load[0].assume_role_policy).Statement[0].Action == "sts:AssumeRole",
      jsondecode(aws_iam_role.rollback[0].assume_role_policy).Statement[0].Principal.AWS == "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000",
      !strcontains(aws_iam_role.load[0].assume_role_policy, "\"*\""),
      !strcontains(aws_iam_role.rollback[0].assume_role_policy, "\"*\""),
    ])
    error_message = "Trust must name exactly the operator role, with sts:AssumeRole only and no wildcard."
  }

  # Load role: the exact allowed action set. Extra actions fail.
  assert {
    condition = sort(distinct(flatten([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Action if s.Effect == "Allow"]))) == sort([
      "dynamodb:ConditionCheckItem", "dynamodb:DescribeTable", "dynamodb:DeleteItem", "dynamodb:GetItem",
      "dynamodb:PutItem", "dynamodb:Query", "dynamodb:Scan", "dynamodb:UpdateItem",
    ])
    error_message = "The load role must allow exactly the contract actions and no more."
  }
  # Rollback role: the exact allowed action set.
  assert {
    condition = sort(distinct(flatten([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Action if s.Effect == "Allow"]))) == sort([
      "dynamodb:ConditionCheckItem", "dynamodb:DescribeTable", "dynamodb:DeleteItem", "dynamodb:GetItem",
      "dynamodb:PutItem", "dynamodb:Query", "dynamodb:Scan", "dynamodb:UpdateItem",
    ])
    error_message = "The rollback role must allow exactly the contract actions and no more."
  }

  # Per statement: the exact action set of each table statement (the union above cannot catch an action moved between statements).
  assert {
    condition = alltrue([
      sort(one([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Action if s.Sid == "IdentityTableLoad"])) == sort(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Action if s.Sid == "AccountStatusTableLoad"])) == sort(["dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Action if s.Sid == "RunStoreItems"])) == sort(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Action if s.Sid == "RunStoreLockRelease"])) == sort(["dynamodb:DeleteItem"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Action if s.Sid == "IdentityTableRollback"])) == sort(["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Action if s.Sid == "AccountStatusTableRollback"])) == sort(["dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:Scan"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Action if s.Sid == "RunStoreItems"])) == sort(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Action if s.Sid == "RunStoreLockAndCheckpointRelease"])) == sort(["dynamodb:DeleteItem"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s.Resource if s.Sid == "IdentityTableLoad"])) == sort(["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-1234-identity"]),
      sort(one([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s.Resource if s.Sid == "AccountStatusTableRollback"])) == sort(["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-1234-account-status"]),
    ])
    error_message = "Each table statement must carry exactly its contract actions on its own table."
  }

  # Exact NotResource set: the three rehearsal table ARNs and no others.
  assert {
    condition = alltrue([
      for role in [aws_iam_role_policy.load[0].policy, aws_iam_role_policy.rollback[0].policy] :
      sort([for s in jsondecode(role).Statement : try(s.NotResource, []) if s.Sid == "DenyTablesOutsideThisRehearsal"][0]) == sort([
        "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-1234-identity",
        "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-1234-account-status",
        "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-identity-stg-1234-transfer-run",
      ])
    ])
    error_message = "NotResource must be exactly the three rehearsal table ARNs of this number."
  }
  # DescribeTable has no condition in either role (a key condition there would block describe).
  assert {
    condition = alltrue([
      [for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : try(s.Condition, "none") if s.Sid == "DescribeRehearsalTables"][0] == "none",
      [for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : try(s.Condition, "none") if s.Sid == "DescribeRehearsalTables"][0] == "none",
    ])
    error_message = "DescribeRehearsalTables must carry no Condition block."
  }
  # Trust principal: exactly the operator ARN, and its account equals the DEV account.
  assert {
    condition = alltrue([
      split(":", jsondecode(aws_iam_role.load[0].assume_role_policy).Statement[0].Principal.AWS)[4] == "111122223333",
      split(":", jsondecode(aws_iam_role.rollback[0].assume_role_policy).Statement[0].Principal.AWS)[4] == "111122223333",
      jsondecode(aws_iam_role.load[0].assume_role_policy).Statement[0].Principal.AWS == "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000",
    ])
    error_message = "Trust principal must be the operator SSO role in the DEV account."
  }

  # Lock and checkpoint release: load deletes the lock key only; rollback also deletes the checkpoint key.
  assert {
    condition = alltrue([
      sort([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : try(s.Condition["ForAllValues:StringEquals"]["dynamodb:LeadingKeys"], []) if s.Sid == "RunStoreLockRelease"][0]) == sort(["LOCK"]),
      sort([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : try(s.Condition["ForAllValues:StringEquals"]["dynamodb:LeadingKeys"], []) if s.Sid == "RunStoreLockAndCheckpointRelease"][0]) == sort(["CHECKPOINT", "LOCK"]),
    ])
    error_message = "DeleteItem on transfer-run must be limited to LOCK (load) and LOCK plus CHECKPOINT (rollback)."
  }
  # Run store reads and writes: only the tool's own key prefixes, with a null guard.
  assert {
    condition = alltrue([
      sort([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"], []) if s.Sid == "RunStoreItems"][0]) == sort(["CHECKPOINT", "LOCK", "INDEX", "RUN#*"]),
      sort([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"], []) if s.Sid == "RunStoreItems"][0]) == sort(["CHECKPOINT", "LOCK", "INDEX", "RUN#*"]),
      [for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : try(s.Condition.Null["dynamodb:LeadingKeys"], "") if s.Sid == "RunStoreItems"][0] == "false",
      [for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : try(s.Condition.Null["dynamodb:LeadingKeys"], "") if s.Sid == "RunStoreItems"][0] == "false",
    ])
    error_message = "transfer-run item access must be limited to the tool's key prefixes and guarded against a missing key."
  }

  # Explicit Denies on both roles: operating tables, other tables, and permission changes.
  assert {
    condition = alltrue([
      length([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s if s.Effect == "Deny" && s.Action == ["dynamodb:*"] && try(s.Resource, []) == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-*"]]) == 1,
      length([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s if s.Effect == "Deny" && s.Action == ["dynamodb:*"] && try(s.Resource, []) == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-*"]]) == 1,
      length([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s if s.Effect == "Deny" && s.Action == ["dynamodb:*"] && length(try(s.NotResource, [])) == 3]) == 1,
      length([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s if s.Effect == "Deny" && s.Action == ["dynamodb:*"] && length(try(s.NotResource, [])) == 3]) == 1,
      length([for s in jsondecode(aws_iam_role_policy.load[0].policy).Statement : s if s.Effect == "Deny" && contains(s.Action, "iam:*") && contains(s.Action, "sts:AssumeRole")]) == 1,
      length([for s in jsondecode(aws_iam_role_policy.rollback[0].policy).Statement : s if s.Effect == "Deny" && contains(s.Action, "iam:*") && contains(s.Action, "sts:AssumeRole")]) == 1,
    ])
    error_message = "Both roles need the explicit Denies for operating tables, other tables and permission changes."
  }
}

run "rejects_bad_rehearsal_number" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "12345"
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.rehearsal_number]
}

run "rejects_name_like_rehearsal_number" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "dev-platform-x"
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.rehearsal_number]
}

run "rejects_wildcard_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:role/*"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_account_root_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:root"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_user_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:user/operator"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_oidc_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_assumed_role_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:sts::111122223333:assumed-role/ops-admin/session"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_other_boundary_name" {
  command = plan

  variables {
    identity_transfer_staging_enabled = true
    rehearsal_number                  = "1"
    operator_role_arn                 = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn          = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }
  expect_failures = [var.permissions_boundary_arn]
}

run "rejects_other_account_sso_operator" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::444455556666:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_non_sso_role_in_same_account" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:role/ci-admin"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}

run "rejects_sso_wildcard_path" {
  command = plan

  variables {
    rehearsal_number         = "1"
    operator_role_arn        = "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_Example_0000000000000000"
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-identity-stg-transfer"
  }
  expect_failures = [var.operator_role_arn]
}
