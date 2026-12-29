# Permission statements of the withdrawn-document erase function (RPL-633). Exact: no PutItem or batch verb (UpdateItem can still
# create an item when its key is absent, so it is limited to ACCT#* keys), no table administration, no other
# table or parameter, no write to the account-status table. The erase tool deletes document-hub rows of withdrawn accounts only.
#   document hub table   DescribeTable (shape check). Write statements (DeleteItem, UpdateItem) only when write_enabled.
#                        Query with projection pk, sk, type, schemaVersion, status on ACCT#* and RL#* only.
#                        DeleteItem on ACCT#* and RL#* keys, only when the request does not ask for the old item back (NONE).
#                        UpdateItem on ACCT#* keys only (closing the usage row), same no-return condition.
#                        The hub ceiling copies the erasure ceiling in environments/dev/release-boundaries/document-hub-roles.tf
#                        (dev-platform-document-hub-erasure). Keep the two in step.
#   account-status table Scan with projection accountId, accountStatus, withdrawnAt (Select SPECIFIC_ATTRIBUTES), GetItem.
#                        ConditionCheckItem only when write_enabled (it guards the delete transaction). No write to it.
#   SSM                  ssm:GetParameter on /dev/platform/devai-grant/account-status-table, one parameter.
#   logs                 CreateLogStream, PutLogEvents on the function's own log group.
#   scheduler role       lambda:InvokeFunction on this function, one ARN (no qualifier).

locals {
  table_arn    = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/%s"
  status_arn   = format(local.table_arn, var.account_status_table_name)
  hub_arn      = format(local.table_arn, var.document_hub_table_name)
  ssm_arn      = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/account-status-table"
  log_arn      = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${var.function_name}"
  function_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${var.function_name}"

  read_statements = [
    {
      Sid      = "DocumentHubEraseDescribe"
      Effect   = "Allow"
      Action   = ["dynamodb:DescribeTable"]
      Resource = [local.hub_arn]
    },
    {
      Sid      = "DocumentHubEraseQuery"
      Effect   = "Allow"
      Action   = ["dynamodb:Query"]
      Resource = [local.hub_arn]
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
      Resource = [local.status_arn]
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
      Resource = [local.status_arn]
    },
    {
      Sid      = "DevAiGrantStatusTableName"
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = [local.ssm_arn]
    },
  ]

  # Write statements exist only when write_enabled is true (execute). Preview roles carry none of them.
  write_statements = [
    {
      Sid      = "DocumentHubEraseDeleteRowsNoReturn"
      Effect   = "Allow"
      Action   = ["dynamodb:DeleteItem"]
      Resource = [local.hub_arn]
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
      Resource = [local.hub_arn]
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
      Resource = [local.status_arn]
    },
  ]

  erase_statements = concat(local.read_statements, [for s in local.write_statements : s if var.write_enabled])

  logs_statements = [{
    Sid      = "OwnLogGroupOnly"
    Effect   = "Allow"
    Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    Resource = ["${local.log_arn}:*"]
  }]

  scheduler_statements = [{
    Sid      = "InvokeThisFunctionOnly"
    Effect   = "Allow"
    Action   = ["lambda:InvokeFunction"]
    Resource = [local.function_arn]
  }]
}
