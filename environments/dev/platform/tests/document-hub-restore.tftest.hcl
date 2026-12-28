# RPL-633: document hub restore role. Mock provider, plan only. No AWS call.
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


run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role.document_hub_restore) + length(aws_iam_role_policy.document_hub_restore) == 0 && output.document_hub_restore_role_arn == null
    error_message = "The default must create no restore role and no restore policy."
  }
}

run "exact_role_and_boundary" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition = jsondecode(aws_iam_role.document_hub_restore[0].assume_role_policy) == jsondecode(jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "ApprovedRoleOnly"
        Effect    = "Allow"
        Principal = { AWS = ["arn:aws:iam::111122223333:role/example-operator"] }
        Action    = "sts:AssumeRole"
      }]
    })) && aws_iam_role.document_hub_restore[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    error_message = "Only the approved role may assume the restore role, and it must carry its boundary."
  }
}

# Exact equality with the action list the re-delete tool makes (see the runbook section 4). Any other action, table, key or
# attribute fails here.
run "exact_policy" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.document_hub_restore[0].policy) == jsondecode(jsonencode({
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
            StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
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
            StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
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
            StringEquals                = { "dynamodb:Select" = "SPECIFIC_ATTRIBUTES" }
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
    error_message = "The restore role may use only the calls of the re-delete tool, on the live table (read), the restored table and the status table (read or check) as listed."
  }
}

run "no_wildcard" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : alltrue([for r in s.Resource : !strcontains(r, "*")]) && alltrue([for a in s.Action : !strcontains(a, "*")])])
    error_message = "No wildcard in any Resource or Action of the restore role."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "\"Resource\":\"*\"") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "\"Action\":\"*\"")
    error_message = "No bare wildcard Resource or Action."
  }
}

run "live_and_status_are_not_written" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : s if contains(s.Resource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-document-hub") && anytrue([for a in s.Action : contains(["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:TransactWriteItems", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable", "dynamodb:RestoreTableFromBackup"], a)])]) == 0
    error_message = "The live document hub table is read only for this role."
  }
  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : s if contains(s.Resource, "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status") && anytrue([for a in s.Action : contains(["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable"], a)])]) == 0
    error_message = "The account status table gets no write action from this role."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "iam:") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "lambda:") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "dynamodb:CreateTable") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "dynamodb:RestoreTableFromBackup") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "dynamodb:DeleteTable")
    error_message = "No IAM, Lambda, table create, restore or delete action in the restore role."
  }
}

run "needs_a_trusted_role" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  expect_failures = [aws_iam_role.document_hub_restore]
}

run "needs_a_boundary" {
  command = plan

  variables {
    document_hub_restore_role_enabled     = true
    document_hub_restore_trusted_role_arn = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_table_name       = "dev-platform-document-hub-restored-check"
  }

  expect_failures = [aws_iam_role.document_hub_restore]
}

run "needs_a_restored_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
  }

  expect_failures = [aws_iam_role.document_hub_restore]
}

run "refuses_the_live_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_the_status_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-account-status"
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

run "refuses_another_account_role" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::000000000000:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  expect_failures = [aws_iam_role.document_hub_restore]
}

run "refuses_account_root" {
  command = plan

  variables {
    document_hub_restore_trusted_role_arn = "arn:aws:iam::111122223333:root"
  }

  expect_failures = [var.document_hub_restore_trusted_role_arn]
}

run "refuses_wildcard_role" {
  command = plan

  variables {
    document_hub_restore_trusted_role_arn = "arn:aws:iam::111122223333:role/*"
  }

  expect_failures = [var.document_hub_restore_trusted_role_arn]
}

run "tool_policy_has_no_transaction_action" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "TransactWriteItems") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "BatchWriteItem")
    error_message = "The role names per-item actions only. TransactWriteItems is not an IAM action of this role."
  }
}

run "tool_ssm_read_is_exact" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  assert {
    condition     = toset(flatten([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : s.Resource if s.Sid == "ToolConnectSsmParamRead"])) == toset(["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/aws-account-id", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/region", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/identity-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/account-status-table", "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/handoff-table"]) && length([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : s if s.Sid == "ToolConnectSsmParamRead" && s.Action == ["ssm:GetParameter"]]) == 1
    error_message = "The SSM read must be exactly the five tool parameters with ssm:GetParameter only."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "kms:") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "ssm:Put") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "ssm:Describe") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "GetParametersByPath") && !strcontains(aws_iam_role_policy.document_hub_restore[0].policy, "ssm:GetParameters\"")
    error_message = "No decryption, path read, describe or write on SSM."
  }
}

run "refuses_identity_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-identity"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_handoff_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-identity-handoff"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_oauth_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-oauth-state"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_account_status_table_name" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-account-status"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_empty_restored_suffix" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_suffix_with_upper_case" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-Check"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "refuses_a_name_outside_the_prefix" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-copy"
  }

  expect_failures = [var.document_hub_restore_table_name]
}

run "attribute_lists_name_pk_and_sk" {
  command = plan

  variables {
    document_hub_restore_role_enabled             = true
    document_hub_restore_trusted_role_arn         = "arn:aws:iam::111122223333:role/example-operator"
    document_hub_restore_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-document-hub-restore"
    document_hub_restore_table_name               = "dev-platform-document-hub-restored-check"
  }

  # Every dynamodb:Attributes list must name the primary key (pk and sk). Four statements carry such a list.
  assert {
    condition     = length([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : s if contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "pk")]) == 4
    error_message = "Expected four statements with a dynamodb:Attributes list (live scan, digest scan, query, get)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_role_policy.document_hub_restore[0].policy).Statement : length(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], [])) == 0 || (contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "pk") && contains(try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], []), "sk"))])
    error_message = "Every dynamodb:Attributes list must include both pk and sk (the primary key), or AWS denies the read."
  }
}
