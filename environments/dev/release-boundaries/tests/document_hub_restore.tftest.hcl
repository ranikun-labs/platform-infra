# RPL-633 restore boundary for the document hub. Mock provider, plan only. No AWS call.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

# The eight release boundaries are import blocks, which a mock provider cannot import.
override_resource {
  target = aws_iam_policy.publish["carelog"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["carelog"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["finance"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["finance"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["core"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["core"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy" }
}

override_resource {
  target = aws_iam_policy.publish["gateway"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish" }
}

override_resource {
  target = aws_iam_policy.deploy["gateway"]
  values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy" }
}

variables {
  aws_account_id        = "111122223333"
  db_cluster_identifier = "dev-shared-aurora"
}


run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_policy.document_hub_restore) == 0 && output.document_hub_restore_boundary_arn == null
    error_message = "The restore boundary must not exist while its switch is off, and its output must be null."
  }
}

# Same statements as the role policy in environments/dev/platform (document-hub-restore.tf). Exact equality.
run "exact_boundary" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition = jsondecode(aws_iam_policy.document_hub_restore[0].policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "LiveDocumentHubDescribe"
          Effect   = "Allow"
          Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        },
        {
          Sid      = "LiveDocumentHubScanMarks"
          Effect   = "Allow"
          Action   = ["dynamodb:Scan"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
          Condition = {
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
            StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
            Null                        = { "dynamodb:Attributes" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubDescribe"
          Effect   = "Allow"
          Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeTimeToLive", "dynamodb:DescribeContinuousBackups"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
        },
        {
          Sid      = "RestoredDocumentHubScanDigest"
          Effect   = "Allow"
          Action   = ["dynamodb:Scan"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "version", "contentVersion", "status"] }
            StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
            Null                        = { "dynamodb:Attributes" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubQueryAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:Query"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status", "sizeBytes", "categoryId", "documentCount", "usedBytes", "categoryCount", "version"] }
            StringEqualsIfExists        = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
            Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubGetAccountRow"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
            "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "status", "sizeBytes", "categoryId", "version"] }
            Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubWriteAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
            StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubDeleteAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:DeleteItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
            StringEqualsIfExists      = { "dynamodb:ReturnValues" = "NONE" }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
        {
          Sid      = "RestoredDocumentHubConditionCheckAccountRows"
          Effect   = "Allow"
          Action   = ["dynamodb:ConditionCheckItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub-restored-check"]
          Condition = {
            "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
            Null                      = { "dynamodb:LeadingKeys" = "false" }
          }
        },
        {
          Sid      = "AccountStatusReadAndCheck"
          Effect   = "Allow"
          Action   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
          Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"]
        },
        {
          Sid      = "ToolConnectSsmParamRead"
          Effect   = "Allow"
          Action   = ["ssm:GetParameter"]
          Resource = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/aws-account-id", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/region", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/identity-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/handoff-table"]
        },
      ]
    }))
    error_message = "The restore boundary must equal the restore role policy (the same calls, on the same tables)."
  }
  assert {
    condition     = aws_iam_policy.document_hub_restore[0].path == "/dev-boundary/" && aws_iam_policy.document_hub_restore[0].name == "dev-platform-document-hub-restore"
    error_message = "The boundary must be /dev-boundary/dev-platform-document-hub-restore."
  }
}

run "no_wildcard" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : alltrue([for r in s.Resource : !strcontains(r, "*")]) && alltrue([for a in s.Action : !strcontains(a, "*")])])
    error_message = "No wildcard in any Resource or Action of the restore boundary."
  }
}

run "live_and_status_are_not_written" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : s if contains(s.Resource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub") && anytrue([for a in s.Action : contains(["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:TransactWriteItems", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable", "dynamodb:RestoreTableFromBackup"], a)])]) == 0
    error_message = "The live document hub table is read only under the restore boundary."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : s if contains(s.Resource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status") && anytrue([for a in s.Action : contains(["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable"], a)])]) == 0
    error_message = "The account status table gets no write action under the restore boundary."
  }
}

run "refuses_the_live_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_a_wildcard_table_name" {
  command = plan

  variables {
    document_hub_restore_table_name = "dev-platform-document-hub-*"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "needs_a_restored_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
  }

  expect_failures = [aws_iam_policy.document_hub_restore]
}

run "refuses_the_status_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-account-status"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "tool_policy_has_no_transaction_action" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = !strcontains(aws_iam_policy.document_hub_restore[0].policy, "TransactWriteItems") && !strcontains(aws_iam_policy.document_hub_restore[0].policy, "BatchWriteItem")
    error_message = "The role names per-item actions only. TransactWriteItems is not an IAM action of this role."
  }
}

run "tool_ssm_read_is_exact" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = toset(flatten([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : s.Resource if s.Sid == "ToolConnectSsmParamRead"])) == toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/aws-account-id", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/region", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/identity-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/handoff-table"]) && length([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : s if s.Sid == "ToolConnectSsmParamRead" && s.Action == ["ssm:GetParameter"]]) == 1
    error_message = "The SSM read must be exactly the five tool parameters with ssm:GetParameter only."
  }
  assert {
    condition     = !strcontains(aws_iam_policy.document_hub_restore[0].policy, "kms:") && !strcontains(aws_iam_policy.document_hub_restore[0].policy, "ssm:Put") && !strcontains(aws_iam_policy.document_hub_restore[0].policy, "ssm:Describe") && !strcontains(aws_iam_policy.document_hub_restore[0].policy, "GetParametersByPath") && !strcontains(aws_iam_policy.document_hub_restore[0].policy, "ssm:GetParameters\"")
    error_message = "No decryption, path read, describe or write on SSM."
  }
}

run "refuses_identity_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-identity"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_handoff_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-identity-handoff"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_oauth_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-oauth-state"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_account_status_table_name" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-account-status"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_empty_restored_suffix" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_suffix_with_upper_case" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-Check"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_a_name_outside_the_prefix" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-copy"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "attribute_lists_name_pk_and_sk" {
  command = plan

  variables {
    document_hub_restore_boundary_enabled = true
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  # Every dynamodb:Attributes list must name the primary key (pk and sk). Four statements carry such a list.
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : s if contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "pk")]) == 4
    error_message = "Expected four statements with a dynamodb:Attributes list (live scan, digest scan, query, get)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.document_hub_restore[0].policy).Statement : length(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], [])) == 0 || (contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "pk") && contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "sk"))])
    error_message = "Every dynamodb:Attributes list must include both pk and sk (the primary key), or AWS denies the read."
  }
}
