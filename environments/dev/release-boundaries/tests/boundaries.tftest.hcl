# Mocked contract tests: no AWS calls. Plan-only, so no state is read or written.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333", arn = "arn:aws:sts::111122223333:assumed-role/test/test", id = "111122223333", user_id = "test" }
  }
}

variables {
  aws_account_id = "123456789012"
  aws_region     = "ap-northeast-2"
  cluster_name   = "dev-shared"
  # Test fixture only. The real DEV cluster identifier is a reviewed input, not committed here.
  db_cluster_identifier = "dev-shared-aurora"
}

run "eight_boundaries_at_live_paths" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  assert {
    condition     = length(local.services) == 4
    error_message = "Exactly four release services (carelog, finance, core, gateway) must have publish and deploy boundaries."
  }
  assert {
    condition     = aws_iam_policy.deploy["carelog"].path == "/dev-boundary/" && aws_iam_policy.publish["carelog"].path == "/dev-boundary/"
    error_message = "Boundaries must use the live path /dev-boundary/."
  }
  assert {
    condition     = aws_iam_policy.deploy["carelog"].name == "ranikun-carelog-dev-api-github-deploy"
    error_message = "Boundary name must be <service>-github-<phase>."
  }
}

run "reject_wrong_account_format" {
  command = plan
  variables {
    aws_account_id = "1244950934"
  }
  expect_failures = [var.aws_account_id]
}

run "reject_non_dev_cluster" {
  command = plan
  variables {
    cluster_name = "prod-shared"
  }
  expect_failures = [var.cluster_name]
}

# Content contract for the carelog deploy document (v2). Reads the statement inputs of the data source (plan-time
# config), so a change to the policy body fails here before any apply. The release role may tag only with
# td-source=release at RegisterTaskDefinition, and only on the carelog task-definition family.
run "carelog_deploy_statement_contract" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]) == 1
    error_message = "carelog deploy must contain exactly one ecs:TagResource statement."
  }
  assert {
    condition     = length(one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).actions) == 1
    error_message = "The ecs:TagResource statement must allow only ecs:TagResource (no extra actions)."
  }
  assert {
    condition     = length(one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).resources) == 1 && contains(one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).resources, "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:task-definition/ranikun-carelog-dev-api:*")
    error_message = "ecs:TagResource must be limited to the carelog task-definition family ARN."
  }
  assert {
    condition     = length(one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).condition) == 2
    error_message = "ecs:TagResource must carry exactly two conditions (CreateAction and request tag)."
  }
  assert {
    condition     = length([for c in one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).condition : c if c.test == "StringEquals" && c.variable == "ecs:CreateAction" && length(c.values) == 1 && contains(c.values, "RegisterTaskDefinition")]) == 1
    error_message = "ecs:TagResource must be conditioned on ecs:CreateAction=RegisterTaskDefinition."
  }
  assert {
    condition     = length([for c in one([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:TagResource")]).condition : c if c.test == "StringEquals" && c.variable == "aws:RequestTag/ranikun:td-source" && length(c.values) == 1 && contains(c.values, "release")]) == 1
    error_message = "ecs:TagResource must be conditioned on aws:RequestTag/ranikun:td-source=release."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:ListTagsForResource")]) == 1 && contains([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:ListTagsForResource")][0].resources, "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:task-definition/ranikun-carelog-dev-api:*")
    error_message = "ecs:ListTagsForResource must be limited to the carelog task-definition family ARN."
  }
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.deploy["carelog"].statement : alltrue([for r in s.resources : r != "*"]) || alltrue([for a in s.actions : contains(["ecs:DescribeTaskDefinition", "ecs:ListTaskDefinitions"], a)])])
    error_message = "Only ecs:DescribeTaskDefinition and ecs:ListTaskDefinitions may use resource \"*\" in the carelog deploy document."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy["carelog"].statement : s if contains(s.actions, "ecs:ListTaskDefinitions") && length(s.actions) == 1 && contains(s.resources, "*")]) == 1
    error_message = "ecs:ListTaskDefinitions must be its own statement with resource \"*\"."
  }
}

# carelog migrate scope (RPL-387): the statements in deploy_migrate mirror the #40 inline policy 1:1 and stay on the
# migrate family, the migrate execution role, this cluster and this cluster's snapshots. Nothing is "*".
run "carelog_migrate_scope_contract" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deploy_migrate.statement) == 6
    error_message = "The carelog migrate scope must have exactly six statements (RunTask, RegisterTaskDefinition, DescribeTasks, PassRole, CreateDBClusterSnapshot, DescribeDBClusterSnapshots)."
  }
  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.deploy_migrate.statement : alltrue([for r in s.resources : r != "*"])])
    error_message = "No migrate statement may use resource \"*\"."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy_migrate.statement : s if contains(s.actions, "iam:PassRole") && contains(s.resources, "arn:aws:iam::${var.aws_account_id}:role/dev-carelog-migrate-execution") && length(s.resources) == 1]) == 1
    error_message = "iam:PassRole must name only the migrate execution role."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy_migrate.statement : s if contains(s.actions, "ecs:RunTask") && contains(s.resources, "arn:aws:ecs:${var.aws_region}:${var.aws_account_id}:task-definition/dev-carelog-migrate:*")]) == 1
    error_message = "ecs:RunTask must be limited to the dev-carelog-migrate family."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy_migrate.statement : s if contains(s.actions, "rds:CreateDBClusterSnapshot") && contains(s.resources, "arn:aws:rds:${var.aws_region}:${var.aws_account_id}:cluster:dev-shared-aurora")]) == 1
    error_message = "rds:CreateDBClusterSnapshot must include the DEV cluster ARN."
  }
}

# RPL-387: carelog migrate execution boundary. The action set and the resource set are fixed. Only
# ecr:GetAuthorizationToken may use "*" (no resource-level support). Policy is a new resource, so no import override.
run "migrate_execution_boundary_contract" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }
  assert {
    condition     = aws_iam_policy.migrate_execution.name == "dev-carelog-migrate-execution" && aws_iam_policy.migrate_execution.path == "/dev-boundary/"
    error_message = "Migrate execution boundary must be /dev-boundary/dev-carelog-migrate-execution."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.migrate_execution.statement : s.actions])) == toset(["ecr:GetAuthorizationToken", "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue"])
    error_message = "Migrate execution boundary must allow exactly the seven actions of migrate.tf migrate_execution."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.migrate_execution.statement : s.resources])) == toset(["*", "arn:aws:ecr:ap-northeast-2:123456789012:repository/ranikun/carelog/api", "arn:aws:logs:ap-northeast-2:123456789012:log-group:/ecs/dev-carelog-migrate:*", "arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/carelog/migrate-db-??????"])
    error_message = "Migrate execution boundary resources are fixed: ECR repo, migrate log group, migrate DB secret pattern, and \"*\" for GetAuthorizationToken only."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.migrate_execution.statement) == 4 && alltrue([for s in data.aws_iam_policy_document.migrate_execution.statement : !contains(s.resources, "*") || (length(s.actions) == 1 && contains(s.actions, "ecr:GetAuthorizationToken"))])
    error_message = "Only ecr:GetAuthorizationToken may be paired with resource \"*\" in the migrate execution boundary."
  }
}

# U-10 Core task boundary (Owner decision 2026-12-10). Ceiling = Core DynamoDB item actions on the 4 platform tables.
run "core_task_boundary_ceiling" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }

  assert {
    condition     = aws_iam_policy.core_task.path == "/dev-boundary/" && aws_iam_policy.core_task.name == "dev-platform-core-task"
    error_message = "Core task boundary must be /dev-boundary/dev-platform-core-task."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.core_task.policy).Statement : s.Action])))) == jsonencode(["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem"])
    error_message = "Core boundary actions must be exactly GetItem, PutItem, UpdateItem, Query (item actions only)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.core_task.policy).Statement : s.Effect == "Allow"])
    error_message = "The Core boundary is a pure ceiling: Allow statements only, no Deny."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.core_task.policy).Statement : alltrue([for r in s.Resource : strcontains(r, ":table/dev-platform-")])])
    error_message = "Every Core boundary resource must be a dev-platform-<name> table or its index."
  }

  assert {
    condition     = alltrue([for n in ["account-status", "identity-handoff", "oauth-state", "snapshot-session-revocation"] : anytrue([for s in jsondecode(aws_iam_policy.core_task.policy).Statement : anytrue([for r in s.Resource : endswith(r, ":table/dev-platform-${n}")])])])
    error_message = "All four platform tables must be in the Core boundary ceiling."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(aws_iam_policy.core_task.policy).Statement : anytrue([for a in s.Action : a == "dynamodb:DeleteItem" || a == "dynamodb:Scan" || a == "dynamodb:BatchGetItem" || a == "dynamodb:BatchWriteItem" || a == "dynamodb:TransactWriteItems" || a == "dynamodb:ExecuteStatement"])])
    error_message = "Core boundary must not include DeleteItem, Scan, batch, transaction or PartiQL actions."
  }
}

# RPL-387 W1: the carelog deploy boundary grants exactly ssm:GetParameter and ssm:PutParameter on one parameter ARN.
# No other service's deploy document carries any ssm action. The carelog deploy document merges this statement set
# through source_policy_documents, so the wiring is asserted by count.
run "carelog_db_applied_sha_ssm_contract" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = length(data.aws_iam_policy_document.deploy_db_applied_sha.statement) == 1
    error_message = "The carelog applied-SHA scope must be exactly one statement."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha.statement : s.actions])) == toset(["ssm:GetParameter", "ssm:PutParameter"])
    error_message = "The applied-SHA scope must allow exactly ssm:GetParameter and ssm:PutParameter."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha.statement : s.resources])) == toset(["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/carelog/db-applied-sha"])
    error_message = "The applied-SHA scope must name exactly the carelog db-applied-sha parameter ARN (no wildcard)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deploy_db_applied_sha.statement) == 1 && length(data.aws_iam_policy_document.deploy["carelog"].source_policy_documents) == 2
    error_message = "The carelog deploy boundary must merge the migrate and applied-SHA statement sets (two source documents)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deploy["finance"].source_policy_documents) == 0 && length(data.aws_iam_policy_document.deploy["core"].source_policy_documents) == 0 && length(data.aws_iam_policy_document.deploy["gateway"].source_policy_documents) == 0
    error_message = "Only the carelog deploy boundary may merge carelog-specific statement sets."
  }
  assert {
    condition     = length([for s in data.aws_iam_policy_document.deploy["finance"].statement : s if anytrue([for a in s.actions : startswith(a, "ssm:")])]) == 0 && length([for s in data.aws_iam_policy_document.deploy["core"].statement : s if anytrue([for a in s.actions : startswith(a, "ssm:")])]) == 0 && length([for s in data.aws_iam_policy_document.deploy["gateway"].statement : s if anytrue([for a in s.actions : startswith(a, "ssm:")])]) == 0
    error_message = "finance, core and gateway deploy boundaries must carry no ssm actions."
  }
}

# U-10 Lambda boundary ceiling: 6 item actions on the 4 platform tables (+ index Query), and log stream writes on
# /aws/lambda/dev-platform-* only. No Scan, batch, transaction, PartiQL, log group creation, or Deny.
run "lambda_boundary_ceiling" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }

  assert {
    condition     = aws_iam_policy.lambda.path == "/dev-boundary/" && aws_iam_policy.lambda.name == "dev-platform-lambda"
    error_message = "Lambda boundary must be /dev-boundary/dev-platform-lambda."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Action])))) == jsonencode(sort(["dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem", "kms:Decrypt", "logs:CreateLogStream", "logs:PutLogEvents", "ssm:GetParameter"]))
    error_message = "Lambda boundary actions must be exactly the 6 DynamoDB item actions, CreateLogStream, PutLogEvents, ssm:GetParameter and kms:Decrypt (RPL-448)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Effect == "Allow"])
    error_message = "The Lambda boundary is a pure ceiling: Allow statements only, no Deny."
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.lambda.policy).Statement) == 4
    error_message = "Lambda boundary must have exactly four statements (DynamoDB ceiling, own log groups, oauth SSM read, SSM KMS decrypt)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Sid != "LambdaDynamoDbItemCeiling" || alltrue([for r in s.Resource : strcontains(r, ":table/dev-platform-")])])
    error_message = "Every DynamoDB resource in the Lambda boundary must be a dev-platform-<name> table or its index."
  }

  assert {
    condition     = alltrue([for n in ["account-status", "identity-handoff", "oauth-state", "snapshot-session-revocation"] : anytrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : anytrue([for r in s.Resource : endswith(r, ":table/dev-platform-${n}")])])])
    error_message = "All four platform tables must be in the Lambda boundary ceiling."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Sid != "LambdaOwnLogGroupsWrite" || (length(s.Resource) == 1 && s.Resource[0] == "arn:aws:logs:ap-northeast-2:123456789012:log-group:/aws/lambda/dev-platform-*:*")])
    error_message = "Log writes must be capped to /aws/lambda/dev-platform-*:* only."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : anytrue([for a in s.Action : a == "dynamodb:Scan" || a == "dynamodb:BatchGetItem" || a == "dynamodb:BatchWriteItem" || a == "dynamodb:TransactWriteItems" || a == "dynamodb:TransactGetItems" || a == "dynamodb:ExecuteStatement" || a == "logs:CreateLogGroup" || a == "logs:*" || a == "dynamodb:*"])])
    error_message = "Lambda boundary must not include Scan, batch, transaction, PartiQL, CreateLogGroup or wildcard actions."
  }

  # RPL-448: SSM ceiling is GetParameter on the oauth path only; Decrypt only via SSM. No Resource wildcard beyond that.
  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s if s.Sid == "LambdaOauthSsmParamRead" && s.Effect == "Allow" && s.Action == ["ssm:GetParameter"] && s.Resource == ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/dev/platform/oauth/*"] && !can(s.Condition)]) == 1
    error_message = "Lambda boundary must allow ssm:GetParameter on parameter/dev/platform/oauth/* only."
  }

  assert {
    condition     = length([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s if s.Sid == "LambdaOauthSsmKmsDecrypt" && s.Effect == "Allow" && s.Action == ["kms:Decrypt"] && s.Resource == ["arn:aws:kms:ap-northeast-2:123456789012:key/*"] && try(s.Condition, null) == { StringEquals = { "kms:ViaService" = "ssm.ap-northeast-2.amazonaws.com" } }]) == 1
    error_message = "Lambda boundary must allow kms:Decrypt on keys only with kms:ViaService = ssm.<region>.amazonaws.com."
  }

  # Shared dev-platform-lambda boundary: statements are the origin/main pair plus the RPL-448 SSM pair. Beta grants must not appear here.
  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Sid]) == jsonencode(["LambdaDynamoDbItemCeiling", "LambdaOwnLogGroupsWrite", "LambdaOauthSsmParamRead", "LambdaOauthSsmKmsDecrypt"])
    error_message = "Shared dev-platform-lambda boundary must keep exactly its origin/main statements plus the RPL-448 SSM pair. Beta grants belong in dev-platform-beta-lambda."
  }

  # Beta boundary (#73): separate policy for the four beta roles only.
  assert {
    condition     = aws_iam_policy.beta_lambda.name == "dev-platform-beta-lambda" && aws_iam_policy.beta_lambda.path == "/dev-boundary/"
    error_message = "Beta boundary must be /dev-boundary/dev-platform-beta-lambda."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Sid]) == jsonencode(["BetaTableItemCeiling", "BetaSesSendFromNotifyOnly", "BetaOwnLogGroupsWrite"])
    error_message = "Beta boundary must have exactly three statements: beta table, beta SES, beta own log groups."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Action])))) == jsonencode(sort(["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan", "dynamodb:UpdateItem", "logs:CreateLogStream", "logs:PutLogEvents", "ses:SendEmail", "ses:SendRawEmail"]))
    error_message = "Beta boundary actions must be exactly Get/Put/Update/Delete/Scan item, CreateLogStream, PutLogEvents, SendEmail, SendRawEmail."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Sid != "BetaTableItemCeiling" || (sort(s.Action) == sort(["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan", "dynamodb:UpdateItem"]) && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-devai-beta"])])
    error_message = "Beta table ceiling must be exactly Get/Put/Update/Delete/Scan on dev-platform-devai-beta (table ARN only, no index)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Sid != "BetaSesSendFromNotifyOnly" || (try(sort(s.Action), []) == sort(["ses:SendEmail", "ses:SendRawEmail"]) && try(sort(s.Resource), []) == sort(["arn:aws:ses:ap-northeast-2:123456789012:identity/notify.ranikunlabs.com", "arn:aws:ses:ap-northeast-2:123456789012:configuration-set/dev-platform-beta-invite"]) && try(s.Condition.StringEquals["ses:FromAddress"], "") == "invite@notify.ranikunlabs.com")])
    error_message = "Beta SES ceiling: SendEmail and SendRawEmail only, on the notify identity and dev-platform-beta-invite, with ses:FromAddress = invite@notify.ranikunlabs.com."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Sid != "BetaOwnLogGroupsWrite" || s.Resource == ["arn:aws:logs:ap-northeast-2:123456789012:log-group:/aws/lambda/dev-platform-devai-beta-*:*"]])
    error_message = "Beta log writes must be limited to the beta functions' own log groups."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Effect == "Allow" && alltrue([for r in s.Resource : r != "*"]) && alltrue([for a in s.Action : a != "*" && !endswith(a, ":*")])])
    error_message = "Beta boundary: Allow only, no * resource, no wildcard action (ses:*, dynamodb:*, logs:*)."
  }

  # RPL-525: Scan/DeleteItem ceiling is table-only.
  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : !anytrue([for a in s.Action : a == "dynamodb:Scan" || a == "dynamodb:DeleteItem"]) || (s.Sid == "BetaTableItemCeiling" && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-devai-beta"])])
    error_message = "Beta Scan/DeleteItem must apply to the beta table ARN only (no index, no wildcard)."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : anytrue([for a in s.Action : a == "dynamodb:Scan"])])
    error_message = "Shared dev-platform-lambda boundary must still have no Scan."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : anytrue([for a in s.Action : a == "dynamodb:BatchWriteItem" || a == "dynamodb:TransactGetItems" || a == "dynamodb:ExecuteStatement" || a == "dynamodb:*" || a == "*"])])
    error_message = "Beta boundary must not include BatchWriteItem, TransactGetItems, ExecuteStatement or wildcards."
  }
}

# RPL-537: grant operator boundary. Item-level ceiling only, no Aurora action, no wildcard action.
run "devai_grant_operator_boundary_ceiling" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }


  assert {
    condition     = aws_iam_policy.devai_grant_operator.name == "dev-platform-devai-grant-operator" && aws_iam_policy.devai_grant_operator.path == "/dev-boundary/"
    error_message = "The grant operator boundary must live at /dev-boundary/dev-platform-devai-grant-operator."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.devai_grant_operator.policy).Statement : s.Action])))) == jsonencode(["dynamodb:GetItem", "dynamodb:UpdateItem", "ssm:GetParameter"])
    error_message = "The grant operator boundary must allow exactly ssm:GetParameter, dynamodb:GetItem and dynamodb:UpdateItem (no rds-db, no secretsmanager)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_policy.devai_grant_operator.policy).Statement : s.Effect == "Allow" && (
      s.Sid == "GrantTargetParamRead" ? s.Resource == ["arn:aws:ssm:ap-northeast-2:123456789012:parameter/dev/platform/devai-grant/*"] : s.Resource == ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-account-status"]
    )])
    error_message = "The grant operator boundary resources must be the devai-grant SSM path and the account-status table only."
  }
}

# Same ceiling with the identity table set: the item actions of the CLI DynamoDB mode (RPL-446, RPL-537) and one secret.
run "devai_grant_operator_boundary_with_identity_table" {
  command = plan
  variables {
    identity_lambda_identity_table_name = "test-dev-identity"
  }
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }


  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.devai_grant_operator.policy).Statement : s.Action])))) == jsonencode(["dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "secretsmanager:GetSecretValue", "ssm:GetParameter"])
    error_message = "With the identity table set, the grant boundary must allow exactly the CLI item actions and one secret read (no rds-db, no Query, Scan or DeleteItem)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_policy.devai_grant_operator.policy).Statement : contains(["IdentityAuditWrite", "IdentityRevokePendingCheck", "IdentityProfileExistsCheck"], s.Sid) ? (
      s.Action == [s.Sid == "IdentityAuditWrite" ? "dynamodb:PutItem" : "dynamodb:ConditionCheckItem"] && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:123456789012:table/test-dev-identity"]
    ) : true])
    error_message = "The identity audit and marker check statements must target only the identity table, with one action each."
  }
}

# RPL-537 follow-up: same request list as the platform role test, so role and boundary allow the CLI requests together.
run "devai_grant_operator_access_policy" {
  command = plan
  variables {
    aws_account_id                      = "111122223333"
    identity_lambda_identity_table_name = "test-dev-identity"
  }
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.migrate_execution
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-carelog-migrate-execution"
    }
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_policy.devai_grant_operator.policy).Statement :
      s.Sid == "GrantTargetParamRead" ? s.Resource == ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/*"] :
      s.Sid == "EmailIndexKeyRead" ? s.Resource == ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-??????"] :
      contains(["AccountStatusGetUpdate", "AccountStatusRevokeCheck"], s.Sid) ? s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"] :
      contains(["IdentityAuditWrite", "IdentityRevokePendingCheck", "IdentityProfileExistsCheck", "IdentityEmailIndexRead", "IdentityRevokePendingClose"], s.Sid) && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/test-dev-identity"]
    ])
    error_message = "Every grant boundary statement must target its one named resource."
  }
}

run "devai_grant_operator_access_matrix" {
  command = plan
  module {
    source = "../../../modules/test-iam-eval"
  }
  variables {
    policy_json = run.devai_grant_operator_access_policy.devai_grant_operator_boundary_policy_json
  }

  assert {
    condition     = length(output.wrongly_denied) == 0
    error_message = "The boundary must allow every CLI request. Denied: ${jsonencode(output.wrongly_denied)}"
  }
  assert {
    condition     = length(output.wrongly_allowed) == 0
    error_message = "The boundary must refuse everything else. Allowed: ${jsonencode(output.wrongly_allowed)}"
  }
}

# Identity Lambda boundary (RPL-550). Contract for the ceiling only: exact action set, exact resources (no "*"),
# identity table omitted when the variable is null and added exactly when set, SES pinned to verify@notify.
run "identity_lambda_boundary_ceiling_without_identity_table" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = aws_iam_policy.identity_lambda.name == "dev-platform-identity-lambda" && aws_iam_policy.identity_lambda.path == "/dev-boundary/"
    error_message = "The identity Lambda boundary must live at /dev-boundary/dev-platform-identity-lambda."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Action])))) == jsonencode(["dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue", "ses:SendEmail"])
    error_message = "The identity Lambda boundary must allow exactly the eight actions of the RPL-550 contract (no Scan, Query, Delete, SendRawEmail or wildcard action)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : alltrue([for r in s.Resource : r != "*"])])
    error_message = "The identity Lambda boundary must not use a \"*\" resource."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Resource if s.Sid == "IdentityDynamoDbItemCeiling"]) == jsonencode([["arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-account-status", "arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-identity-handoff"]])
    error_message = "With the identity table variable null, the DynamoDB resources must be exactly account-status and identity-handoff table ARNs (no index, no identity table)."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Resource if s.Sid == "IdentitySesSendFromVerifyOnly"]) == jsonencode([["arn:aws:ses:ap-northeast-2:123456789012:identity/notify.ranikunlabs.com", "arn:aws:ses:ap-northeast-2:123456789012:configuration-set/dev-platform-beta-invite"]])
    error_message = "The SES resources must be the notify identity and the dev-platform-beta-invite configuration set only."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : try(s.Condition.StringEquals["ses:FromAddress"], "") if s.Sid == "IdentitySesSendFromVerifyOnly"]) == jsonencode(["verify@notify.ranikunlabs.com"])
    error_message = "The SES statement must pin ses:FromAddress to verify@notify.ranikunlabs.com."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Resource if s.Sid == "IdentityLogsOwnGroupWrite"]) == jsonencode([["arn:aws:logs:ap-northeast-2:123456789012:log-group:/aws/lambda/ranikun-platform-dev-identity:*"]])
    error_message = "The log write grant must be the identity Lambda log group only."
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Resource if s.Sid == "IdentitySecretsRead"]) == jsonencode([["arn:aws:secretsmanager:ap-northeast-2:123456789012:secret:ranikun/dev/identity/*"]])
    error_message = "The secret read grant must be ranikun/dev/identity/* only."
  }
}

run "identity_lambda_boundary_with_identity_table" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  variables {
    identity_lambda_identity_table_name = "dev-platform-identity"
  }

  assert {
    condition     = jsonencode([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : s.Resource if s.Sid == "IdentityDynamoDbItemCeiling"]) == jsonencode([["arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-account-status", "arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-identity-handoff", "arn:aws:dynamodb:ap-northeast-2:123456789012:table/dev-platform-identity"]])
    error_message = "When the identity table name is set, its exact table ARN must be added and nothing else (no index, no wildcard)."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_policy.identity_lambda.policy).Statement : alltrue([for r in s.Resource : r != "*" && !endswith(r, "/index/*")])])
    error_message = "The identity table grant must not include an index or a wildcard resource."
  }
}

run "reject_invalid_identity_lambda_table_name" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }
  variables {
    identity_lambda_identity_table_name = "bad name/*"
  }
  expect_failures = [var.identity_lambda_identity_table_name]
}

run "identity_lambda_boundary_leaves_existing_boundaries_unchanged" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = aws_iam_policy.lambda.name == "dev-platform-lambda" && aws_iam_policy.lambda.path == "/dev-boundary/" && aws_iam_policy.beta_lambda.name == "dev-platform-beta-lambda" && aws_iam_policy.core_task.name == "dev-platform-core-task" && aws_iam_policy.devai_grant_operator.name == "dev-platform-devai-grant-operator" && aws_iam_policy.migrate_execution.name == "dev-carelog-migrate-execution"
    error_message = "Existing boundaries must keep their names and paths. The identity boundary is an addition only."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.lambda.policy).Statement : s.Action])))) == jsonencode(["dynamodb:ConditionCheckItem", "dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:UpdateItem", "kms:Decrypt", "logs:CreateLogStream", "logs:PutLogEvents", "ssm:GetParameter"])
    error_message = "The shared U-10 Lambda boundary action set must be unchanged by the identity boundary."
  }

  assert {
    condition     = jsonencode(sort(distinct(flatten([for s in jsondecode(aws_iam_policy.beta_lambda.policy).Statement : s.Action])))) == jsonencode(["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Scan", "dynamodb:UpdateItem", "logs:CreateLogStream", "logs:PutLogEvents", "ses:SendEmail", "ses:SendRawEmail"])
    error_message = "The beta Lambda boundary action set must be unchanged by the identity boundary."
  }
}

# RPL-636: core and finance applied-SHA scope on their deploy boundaries. Off by default (no change to the boundaries).
run "core_finance_applied_sha_ssm_default_off" {
  command = plan

  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }


  assert {
    condition     = length(data.aws_iam_policy_document.deploy_db_applied_sha_ssm) == 0 && length(data.aws_iam_policy_document.deploy["core"].source_policy_documents) == 0 && length(data.aws_iam_policy_document.deploy["finance"].source_policy_documents) == 0
    error_message = "With db_applied_sha_ssm_enabled = false, core and finance boundaries must not gain an SSM statement."
  }
}

run "core_finance_applied_sha_ssm_enabled_contract" {
  variables {
    db_applied_sha_ssm_enabled = true
  }
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::111122223333:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  assert {
    condition     = toset(keys(data.aws_iam_policy_document.deploy_db_applied_sha_ssm)) == toset(["core", "finance"])
    error_message = "The SSM scope must exist for exactly core and finance."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha_ssm["core"].statement : s.actions])) == toset(["ssm:GetParameter"]) && toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha_ssm["finance"].statement : s.actions])) == toset(["ssm:GetParameter"])
    error_message = "core and finance boundaries must allow exactly ssm:GetParameter (no PutParameter)."
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha_ssm["core"].statement : s.resources])) == toset(["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/core/db-applied-sha"]) && toset(flatten([for s in data.aws_iam_policy_document.deploy_db_applied_sha_ssm["finance"].statement : s.resources])) == toset(["arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/ranikun/dev/finance/db-applied-sha"])
    error_message = "Each boundary must name exactly its own applied-SHA parameter ARN (no wildcard, no other service)."
  }
  assert {
    condition     = length(data.aws_iam_policy_document.deploy["finance"].source_policy_documents) == 1 && length(data.aws_iam_policy_document.deploy["core"].source_policy_documents) == 1 && length(data.aws_iam_policy_document.deploy["gateway"].source_policy_documents) == 0 && length(data.aws_iam_policy_document.deploy["carelog"].source_policy_documents) == 2
    error_message = "Only core and finance gain one source document; gateway stays empty and carelog keeps its two."
  }
}
