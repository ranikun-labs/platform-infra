# Permission statements of the withdrawal check. Exact: no write, no delete, no table administration, no other table or parameter.
#   account-status table  dynamodb:Scan, projection accountId, accountStatus, withdrawnAt (key is accountId). Null dynamodb:Attributes = false
#                         makes a scan without a projection fail. dynamodb:Select = SPECIFIC_ATTRIBUTES is required: the tool sends
#                         it on every Scan and Query (platform-services dev, scan_status and read_document_hub).
#   document hub table    dynamodb:DescribeTable (shape check), dynamodb:Query with projection pk, sk, type, schemaVersion, status
#                         on partitions ACCT#* and RL#* only (the account id is known only at run time; the wildcard is the only one).
#   SSM                   ssm:GetParameter on /dev/platform/devai-grant/account-status-table, one parameter.
#   logs                  CreateLogStream, PutLogEvents on the function's own log group.
#   scheduler role        lambda:InvokeFunction on the function, one ARN (no qualifier).

locals {
  table_arn    = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/%s"
  status_arn   = format(local.table_arn, var.account_status_table_name)
  hub_arn      = format(local.table_arn, var.document_hub_table_name)
  ssm_arn      = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/dev/platform/devai-grant/account-status-table"
  log_arn      = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${var.function_name}"
  function_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${var.function_name}"

  read_statements = [
    {
      Sid      = "AccountStatusScanProjection"
      Effect   = "Allow"
      Action   = ["dynamodb:Scan"]
      Resource = [local.status_arn]
      Condition = {
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["accountId", "accountStatus", "withdrawnAt"] }
        StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
        "Null"                      = { "dynamodb:Attributes" = "false" } # a request without a projection is refused
      }
    },
    {
      Sid      = "DocumentHubDescribe"
      Effect   = "Allow"
      Action   = ["dynamodb:DescribeTable"]
      Resource = [local.hub_arn]
    },
    {
      Sid      = "DocumentHubQueryProjection"
      Effect   = "Allow"
      Action   = ["dynamodb:Query"]
      Resource = [local.hub_arn]
      Condition = {
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "type", "schemaVersion", "status"] }
        "Null"                      = { "dynamodb:Attributes" = "false" } # a request without a projection is refused
        "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*", "RL#*"] }
        StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
      }
    },
    {
      Sid      = "DevAiGrantStatusTableName"
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = [local.ssm_arn]
    },
  ]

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
