# RPL-633 withdrawn-document erase grant. Pure data module: no provider, no AWS call.
# The literals below are the exact statements. Any change to modules/withdrawal-erase-policy fails here first.
# The hub ceiling must match environments/dev/release-boundaries/document-hub-roles.tf (dev-platform-document-hub-erasure) for the hub
# statements; that is a review check, not a computed one.

variables {
  aws_account_id = "111122223333"
}

run "erase_statements_exact" {
  command = plan

  assert {
    condition = output.erase_statements == [
      {
        Sid      = "DocumentHubEraseDescribe"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
      },
      {
        Sid      = "DocumentHubEraseQuery"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        Condition = {
          "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
          StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false", "dynamodb:Select" = "false" }
        }
      },
      {
        Sid      = "AccountStatusScanProjection"
        Effect   = "Allow"
        Action   = ["dynamodb:Scan"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"]
        Condition = {
          "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "accountStatus", "withdrawnAt"] }
          StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
          "Null"                      = { "dynamodb:Attributes" = "false" }
        }
      },
      {
        Sid      = "AccountStatusGetItem"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"]
      },
      {
        Sid      = "DevAiGrantStatusTableName"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table"]
      },
      {
        Sid      = "DocumentHubEraseDeleteRowsNoReturn"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
          "StringEqualsIfExists"    = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        Sid      = "DocumentHubEraseCloseUsageNoReturn"
        Effect   = "Allow"
        Action   = ["dynamodb:UpdateItem"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub"]
        Condition = {
          "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
          "StringEqualsIfExists"    = { "dynamodb:ReturnValues" = "NONE" }
          Null                      = { "dynamodb:LeadingKeys" = "false" }
        }
      },
      {
        Sid      = "AccountStatusConditionCheck"
        Effect   = "Allow"
        Action   = ["dynamodb:ConditionCheckItem"]
        Resource = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"]
      },
    ]
    error_message = "Erase statements must match the reviewed grant exactly."
  }

  assert {
    condition = output.logs_statements == [{
      Sid      = "OwnLogGroupOnly"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["arn:aws:logs:ap-northeast-2:111122223333:log-group:/aws/lambda/dev-platform-withdrawal-hub-erase:*"]
    }]
    error_message = "Own log group only."
  }

  assert {
    condition = output.scheduler_statements == [{
      Sid      = "InvokeThisFunctionOnly"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-withdrawal-hub-erase"]
    }]
    error_message = "The scheduler may invoke this one function, no qualifier."
  }
}

# No write to the account-status table, no insert, no table administration, no batch or transaction verb anywhere.
run "no_forbidden_actions" {
  command = plan

  assert {
    condition     = length(setintersection(toset(flatten([for s in output.erase_statements : s.Action])), toset(["dynamodb:PutItem", "dynamodb:BatchWriteItem", "dynamodb:TransactWriteItems", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable", "dynamodb:Scan"]))) == 1
    error_message = "Only Scan is allowed among the forbidden-looking verbs, and only on the account-status table with a projection."
  }

  assert {
    condition     = length([for s in output.erase_statements : s if contains(s.Action, "dynamodb:UpdateItem") || contains(s.Action, "dynamodb:DeleteItem")]) == 2
    error_message = "Only the two hub statements (DeleteItem, UpdateItem) may write."
  }
}

# The function ceiling is the role's two statement lists together, and the scheduler ceiling is its own invoke statement.
run "ceiling_is_the_same_grant" {
  command = plan

  assert {
    condition     = jsondecode(output.function_boundary_json).Statement == concat(output.erase_statements, output.logs_statements)
    error_message = "The function ceiling must hold exactly the role statements."
  }

  assert {
    condition     = jsondecode(output.scheduler_boundary_json).Statement == output.scheduler_statements
    error_message = "The scheduler ceiling must hold exactly the invoke statement."
  }
}

run "read_only_mode_has_no_write_action" {
  command = plan
  variables {
    write_enabled = false
  }
  assert {
    condition     = length([for s in output.erase_statements : s if contains(s.Action, "dynamodb:DeleteItem") || contains(s.Action, "dynamodb:UpdateItem") || contains(s.Action, "dynamodb:ConditionCheckItem")]) == 0
    error_message = "Preview role must carry no write or ConditionCheckItem statement."
  }
}
