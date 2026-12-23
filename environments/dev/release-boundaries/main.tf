# Permissions boundaries for the DEV release roles (publish and deploy, per release service) and for the carelog
# migrate execution role (RPL-387, a new boundary created by this root, not imported).
# Administrator local apply only. This root is NOT a CI target: no dev-*-plan or dev-*-apply workflow reads it.
#
# Why this root exists: the 8 boundaries under /dev-boundary/ were created by hand and were outside IaC. The release
# roots (environments/dev/release/*) reference them by ARN only. This root brings them under Terraform management with
# import blocks, so their documents are reviewable in git and drift is visible in plan.
#
# Contract:
#   * Each document below is a semantic reproduction of the live default version read on 2026-12-08 (read-only).
#     Publish (4) and deploy for finance, core, gateway must plan as no-op.
#   * carelog deploy is the one intended change: v1 -> v2, the same action set as finance deploy v2 with the carelog
#     service and ARNs. The three added statements are ecs:ListTaskDefinitions, ecs:ListTagsForResource and
#     ecs:TagResource (release provenance tag only, ecs:CreateAction=RegisterTaskDefinition and
#     aws:RequestTag/ranikun:td-source=release).
#   * RPL-387 (carelog migrate): the carelog deploy document also carries the six statements of the migrate scope
#     (deploy_migrate). They mirror environments/dev/release/carelog/migrate.tf deployer_migrate 1:1. Input:
#     db_cluster_identifier (reviewed DEV value). Apply is an administrator step after the Owner approves.
#   * RPL-387 W1: the carelog deploy document also carries ssm:GetParameter and ssm:PutParameter on the one applied-SHA
#     parameter (deploy_db_applied_sha). Mirrors the grant in environments/dev/release/carelog/db_applied_sha.tf.
#   * prevent_destroy on every policy: removing a boundary while a role still references it breaks the release role.
#
# Not in this root: the roles themselves (dev/release/<owner>), the GitHub OIDC provider, the CI role
# (environments/dev/github-terraform-apply).

locals {
  acct        = var.aws_account_id
  region      = var.aws_region
  cluster_arn = "arn:aws:ecs:${local.region}:${local.acct}:cluster/${var.cluster_name}"

  # Keys are workloads. service = ECS service and family name, which is also the boundary name prefix. ecr = ECR repo.
  services = {
    carelog = { service = "ranikun-carelog-dev-api", ecr = "ranikun/carelog/api" }
    finance = { service = "ranikun-finance-dev-api", ecr = "ranikun/finance/api" }
    core    = { service = "ranikun-platform-dev-core", ecr = "ranikun/platform/core" }
    gateway = { service = "ranikun-platform-dev-gateway", ecr = "ranikun/platform/gateway" }
  }

  # Per-service ARNs derived from the service name, never typed by hand.
  arns = {
    for k, s in local.services : k => {
      service_arn   = "arn:aws:ecs:${local.region}:${local.acct}:service/${var.cluster_name}/${s.service}"
      task_def_arn  = "arn:aws:ecs:${local.region}:${local.acct}:task-definition/${s.service}:*"
      ecr_repo_arn  = "arn:aws:ecr:${local.region}:${local.acct}:repository/${s.ecr}"
      exec_role_arn = "arn:aws:iam::${local.acct}:role/${s.service}-execution"
      task_role_arn = "arn:aws:iam::${local.acct}:role/${s.service}-task"
    }
  }
}

# ---- carelog migrate scope (RPL-387). Same resources as environments/dev/release/carelog/migrate.tf deployer_migrate.
# Added to the carelog deploy boundary only, through source_policy_documents. Statements mirror the inline policy 1:1.

locals {
  migrate = {
    task_def_arn    = "arn:aws:ecs:${local.region}:${local.acct}:task-definition/dev-carelog-migrate:*"
    task_arn_prefix = "arn:aws:ecs:${local.region}:${local.acct}:task/${var.cluster_name}/*"
    exec_role_arn   = "arn:aws:iam::${local.acct}:role/dev-carelog-migrate-execution"
    db_cluster_arn  = "arn:aws:rds:${local.region}:${local.acct}:cluster:${var.db_cluster_identifier}"
    db_snapshot_arn = "arn:aws:rds:${local.region}:${local.acct}:cluster-snapshot:*"
  }
}

# ---- publish boundary: ECR push for exactly one repository. ----------------------------------------------------------

data "aws_iam_policy_document" "publish" {
  for_each = local.services

  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:DescribeImages", "ecr:DescribeImageScanFindings", "ecr:BatchGetImage"]
    resources = [local.arns[each.key].ecr_repo_arn]
  }
}

# ---- deploy boundary: the finance v2 shape, one service per document. ------------------------------------------------

data "aws_iam_policy_document" "deploy" {
  for_each = local.services

  source_policy_documents = each.key == "carelog" ? [data.aws_iam_policy_document.deploy_migrate.json, data.aws_iam_policy_document.deploy_db_applied_sha.json] : (var.db_applied_sha_ssm_enabled && contains(["core", "finance"], each.key) ? [data.aws_iam_policy_document.deploy_db_applied_sha_ssm[each.key].json] : [])

  statement {
    actions   = ["ecs:DescribeServices"]
    resources = [local.arns[each.key].service_arn]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
  }
  statement {
    actions   = ["ecs:UpdateService"]
    resources = [local.arns[each.key].service_arn]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
    condition {
      test     = "ArnLike"
      variable = "ecs:task-definition"
      values   = [local.arns[each.key].task_def_arn]
    }
  }
  # DescribeTaskDefinition does not support resource-level permissions.
  statement {
    actions   = ["ecs:DescribeTaskDefinition"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecs:RegisterTaskDefinition"]
    resources = [local.arns[each.key].task_def_arn]
  }
  statement {
    actions   = ["iam:PassRole"]
    resources = [local.arns[each.key].exec_role_arn, local.arns[each.key].task_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  # ListTaskDefinitions does not support resource-level permissions; the release workflow filters results to its family.
  statement {
    actions   = ["ecs:ListTaskDefinitions"]
    resources = ["*"]
  }
  # Reads the tags of family revisions (describe-task-definition --include TAGS) to find the Terraform baseline.
  statement {
    actions   = ["ecs:ListTagsForResource"]
    resources = [local.arns[each.key].task_def_arn]
  }
  # Release provenance only: the request must carry td-source=release at RegisterTaskDefinition. This role cannot stamp
  # the Terraform baseline tag.
  statement {
    actions   = ["ecs:TagResource"]
    resources = [local.arns[each.key].task_def_arn]
    condition {
      test     = "StringEquals"
      variable = "ecs:CreateAction"
      values   = ["RegisterTaskDefinition"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/ranikun:td-source"
      values   = ["release"]
    }
  }
}

# Carelog migrate statements (RPL-387). Merged into the carelog deploy document only.
data "aws_iam_policy_document" "deploy_migrate" {
  statement {
    actions   = ["ecs:RunTask"]
    resources = [local.migrate.task_def_arn, local.cluster_arn]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
  }
  statement {
    actions   = ["ecs:RegisterTaskDefinition"]
    resources = [local.migrate.task_def_arn]
  }
  statement {
    actions   = ["ecs:DescribeTasks"]
    resources = [local.migrate.task_arn_prefix]
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [local.cluster_arn]
    }
  }
  statement {
    actions   = ["iam:PassRole"]
    resources = [local.migrate.exec_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    actions   = ["rds:CreateDBClusterSnapshot"]
    resources = [local.migrate.db_cluster_arn, local.migrate.db_snapshot_arn]
  }
  statement {
    actions   = ["rds:DescribeDBClusterSnapshots"]
    resources = [local.migrate.db_snapshot_arn]
  }
}

# ---- carelog applied-SHA parameter (RPL-387 W1). Only the carelog deploy boundary, GetParameter and PutParameter on this
# one parameter. Mirrors environments/dev/release/carelog/db_applied_sha.tf (grant on the deployer role). Both must change.
locals {
  db_applied_sha_parameter_arn = "arn:aws:ssm:${local.region}:${local.acct}:parameter/ranikun/dev/carelog/db-applied-sha"
}

data "aws_iam_policy_document" "deploy_db_applied_sha" {
  statement {
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [local.db_applied_sha_parameter_arn]
  }
}

# RPL-636: core and finance get GetParameter only (no PutParameter until a write step exists), each on its own parameter.
# Added to the boundary only when db_applied_sha_ssm_enabled is true, so the default plan is unchanged.
locals {
  db_applied_sha_ssm_arn = {
    core    = "arn:aws:ssm:${local.region}:${local.acct}:parameter/ranikun/dev/core/db-applied-sha"
    finance = "arn:aws:ssm:${local.region}:${local.acct}:parameter/ranikun/dev/finance/db-applied-sha"
  }
}

data "aws_iam_policy_document" "deploy_db_applied_sha_ssm" {
  for_each = var.db_applied_sha_ssm_enabled ? toset(["core", "finance"]) : toset([])

  statement {
    actions   = ["ssm:GetParameter"]
    resources = [local.db_applied_sha_ssm_arn[each.key]]
  }
}

# ---- carelog migrate execution boundary (RPL-387). Cap for role dev-carelog-migrate-execution (release/carelog).
# Each statement is a cap for an action that migrate.tf migrate_execution grants (1:1 action set). The role's effective
# permission stays the intersection with its inline policy, which still names the exact secret and log group.
# GetAuthorizationToken has no resource-level support, so it is the only "*" statement.

locals {
  migrate_execution = {
    log_group_arn = "arn:aws:logs:${local.region}:${local.acct}:log-group:/ecs/dev-carelog-migrate:*"
    ecr_repo_arn  = local.arns["carelog"].ecr_repo_arn
    # Secrets Manager ARNs end with a 6-character suffix. "?" matches exactly one character, so the cap cannot match a
    # longer name under ranikun/dev/carelog/migrate-db.
    secret_arn_glob = "arn:aws:secretsmanager:${local.region}:${local.acct}:secret:ranikun/dev/carelog/migrate-db-??????"
  }
}

data "aws_iam_policy_document" "migrate_execution" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [local.migrate_execution.ecr_repo_arn]
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [local.migrate_execution.log_group_arn]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.migrate_execution.secret_arn_glob]
  }
}

# ---- Managed policies. Path and name are the live values. No description or tags: live has none. -----------------------

resource "aws_iam_policy" "publish" {
  for_each = local.services

  name   = "${each.value.service}-github-publish"
  path   = "/dev-boundary/"
  policy = data.aws_iam_policy_document.publish[each.key].json

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "deploy" {
  for_each = local.services

  name   = "${each.value.service}-github-deploy"
  path   = "/dev-boundary/"
  policy = data.aws_iam_policy_document.deploy[each.key].json

  lifecycle {
    prevent_destroy = true
  }
}

# New in RPL-387: created (not imported). prevent_destroy as the other boundaries.
resource "aws_iam_policy" "migrate_execution" {
  name   = "dev-carelog-migrate-execution"
  path   = "/dev-boundary/"
  policy = data.aws_iam_policy_document.migrate_execution.json

  lifecycle {
    prevent_destroy = true
  }
}

# ---- Core task permissions boundary (U-10, Owner decision 2026-12-10). Ceiling for the DEV Core ECS task role.
# Created here (not imported), same pattern as migrate_execution. The platform root references it by ARN only
# (variable core_task_permissions_boundary_arn). The role's identity policy lives in environments/dev/platform and is
# narrower than this ceiling (for example oauth-state is allowed here but denied by the identity policy).
# Table names are deterministic (dev-platform-<name>, design §17.1). Only item actions and the index Query are capped.

data "aws_caller_identity" "current" {}

locals {
  platform_table_names = ["account-status", "identity-handoff", "oauth-state", "snapshot-session-revocation"]
  platform_table_arns = {
    for n in local.platform_table_names : n => "arn:aws:dynamodb:${local.region}:${data.aws_caller_identity.current.account_id}:table/dev-platform-${n}"
  }
}

# jsonencode (not aws_iam_policy_document) so the document is plan-known and testable without mocks.
locals {
  core_task_boundary_document = {
    Version = "2012-10-17"
    Statement = [{
      Sid      = "CoreDynamoDbItemCeiling"
      Effect   = "Allow"
      Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"]
      Resource = flatten([for arn in values(local.platform_table_arns) : [arn, "${arn}/index/*"]])
    }]
  }
}

resource "aws_iam_policy" "core_task" {
  name   = "dev-platform-core-task"
  path   = "/dev-boundary/"
  policy = jsonencode(local.core_task_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

# ---- Lambda permissions boundary (U-10). Ceiling for the four U-10 Lambda execution roles (platform root, §17.3).
# Created here (not imported). The platform root references it by ARN only (variable lambda_permissions_boundary_arn).
# Each role's identity policy is narrower than this ceiling. SSM GetParameter is capped to /dev/platform/oauth/* (RPL-448). Log writes are capped to /aws/lambda/dev-platform-* only.
# No CreateLogGroup: the platform root creates each log group (14-day retention) before its function exists.

locals {
  lambda_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "LambdaDynamoDbItemCeiling"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:ConditionCheckItem", "dynamodb:Query"]
        Resource = flatten([for arn in values(local.platform_table_arns) : [arn, "${arn}/index/*"]])
      },
      {
        Sid      = "LambdaOwnLogGroupsWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${local.region}:${local.acct}:log-group:/aws/lambda/dev-platform-*:*"]
      },
      {
        # RPL-448: OAuth Lambda reads its two SecureString parameters. Ceiling is the oauth path only, GetParameter only.
        Sid      = "LambdaOauthSsmParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = ["arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/oauth/*"]
      },
      {
        # Decrypt only when called through SSM (alias/aws/ssm managed key). The role policy narrows further by encryption context.
        Sid       = "LambdaOauthSsmKmsDecrypt"
        Effect    = "Allow"
        Action    = ["kms:Decrypt"]
        Resource  = ["arn:aws:kms:${local.region}:${local.acct}:key/*"]
        Condition = { StringEquals = { "kms:ViaService" = "ssm.${local.region}.amazonaws.com" } }
      },
    ]
  }
}

resource "aws_iam_policy" "lambda" {
  name   = "dev-platform-lambda"
  path   = "/dev-boundary/"
  policy = jsonencode(local.lambda_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

# ---- Beta permissions boundary (#73). Ceiling for the four DevAI beta Lambda execution roles ONLY (platform root,
# beta-devai-iam.tf). Separate from the shared dev-platform-lambda above, which is unchanged: the U-10 roles use that
# boundary and must not get beta grants. Scope: the beta table with item actions only (no index), SES send on the notify
# identity and its configuration set with ses:FromAddress pinned, and the beta functions' own log groups only.
# The Scan/DeleteItem ceiling is shared by the four beta roles. It becomes operator-only only when combined with the role
# policies: effective rights are role policy ∩ boundary, and the apply, invite_accept and signup_link role policies
# explicitly Deny Scan and DeleteItem (platform beta-devai-iam.tf; PR #88 narrows the operator's DeleteItem to 4 prefixes). The shared dev-platform-lambda boundary (U-10/OAuth) is unchanged.
# Names match environments/dev/platform/ses-notify.tf and beta-devai-dynamodb.tf. Creating this policy is an
# administrator local apply of this root (Owner Gate). CI never applies this root.

locals {
  beta_table_arn                 = "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-devai-beta"
  beta_ses_identity_arn          = "arn:aws:ses:${local.region}:${local.acct}:identity/notify.ranikunlabs.com"
  beta_ses_configuration_set_arn = "arn:aws:ses:${local.region}:${local.acct}:configuration-set/dev-platform-beta-invite"

  beta_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "BetaTableItemCeiling"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Scan", "dynamodb:DeleteItem"]
        Resource = [local.beta_table_arn]
      },
      {
        Sid      = "BetaSesSendFromNotifyOnly"
        Effect   = "Allow"
        Action   = ["ses:SendEmail", "ses:SendRawEmail"]
        Resource = [local.beta_ses_identity_arn, local.beta_ses_configuration_set_arn]
        Condition = {
          StringEquals = { "ses:FromAddress" = "invite@notify.ranikunlabs.com" }
        }
      },
      {
        Sid      = "BetaOwnLogGroupsWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${local.region}:${local.acct}:log-group:/aws/lambda/dev-platform-devai-beta-*:*"]
      },
    ]
  }
}

resource "aws_iam_policy" "beta_lambda" {
  name   = "dev-platform-beta-lambda"
  path   = "/dev-boundary/"
  policy = jsonencode(local.beta_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

# ---- DEVAI grant operator boundary (RPL-537). Ceiling for the CLI-only role dev-platform-devai-grant-operator (platform root,
# devai-grant-operator.tf) ONLY. A new boundary, so the shared dev-platform-lambda and the beta boundary stay unchanged
# (their ceilings are for Lambda roles and must not widen for a human-assumed role). Ceiling = SSM GetParameter on the
# seven /dev/platform/devai-grant/* parameters' path, and GetItem/UpdateItem on the account-status table (the only actions
# PR #100's grant path calls). No Aurora action (rds-db:connect, Secrets Manager) until a follow-up after approval.
# RPL-446 (platform-services PR #111, DynamoDB mode): PutItem and ConditionCheckItem on the identity table, added only
# when identity_lambda_identity_table_name is set.
# RPL-537 follow-up (platform-services dev @ 9fcd94f, find-account and revoke): ConditionCheckItem on account-status, GetItem
# on the identity EMAIL# rows, UpdateItem on the identity REVOKE_PENDING# rows, and GetSecretValue on the email index HMAC key.
# platform-services PR #146 @ 10af1fd (revoke before email verification): ConditionCheckItem also on the identity ACCT# rows, key attributes only.
# DynamoDB mode only, so they are added together with the identity table. No Query, Scan, DeleteItem or KMS action
# (both tables and the secret use AWS managed keys).
# Creating this policy is an administrator local apply of this root (Owner Gate). CI never applies this root.

locals {
  devai_grant_param_arn_pattern = "arn:aws:ssm:${local.region}:${local.acct}:parameter/dev/platform/devai-grant/*"
  devai_grant_account_status    = "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-account-status"

  # RPL-446: DynamoDB-mode grant on the identity table (PutItem audit row, ConditionCheckItem pending-revoke check).
  # Same table as the Identity Lambda ceiling, so it reuses identity_lambda_identity_table_name. Null omits the
  # statement (fail closed: the platform role's identity actions are then cut off by this ceiling).
  devai_grant_identity_table_arn = var.identity_lambda_identity_table_name == null ? null : "arn:aws:dynamodb:${local.region}:${local.acct}:table/${var.identity_lambda_identity_table_name}"
  # The ? x6 pins the Secrets Manager random suffix (same form as migrate-db), so no longer name matches. The role policy
  # allows the exact ARN only.
  devai_grant_email_hmac_secret_glob = "arn:aws:secretsmanager:${local.region}:${local.acct}:secret:ranikun/dev/identity/devai-email-hmac-key-??????"

  # A for with a filter (not a conditional) keeps statements of different shapes, with or without Condition.
  devai_grant_identity_statements = [for s in [
    {
      # grant and revoke: audit row, with the attributes the CLI writes.
      Sid      = "IdentityAuditWrite"
      Effect   = "Allow"
      Action   = ["dynamodb:PutItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk", "action", "at", "actor", "reason"] }
        Null                        = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # grant: revoke-pending marker check only.
      Sid      = "IdentityRevokePendingCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["REVOKE_PENDING#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # revoke: profile row exists, when the account has no access value yet. Key attributes only (attribute_exists(pk)),
      # because the role has no read on ACCT# rows. The Null checks deny a request without a key or without attributes.
      Sid      = "IdentityProfileExistsCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike"   = { "dynamodb:LeadingKeys" = ["ACCT#*"] }
        "ForAllValues:StringEquals" = { "dynamodb:Attributes" = ["pk", "sk"] }
        Null                        = { "dynamodb:LeadingKeys" = "false", "dynamodb:Attributes" = "false" }
      }
    },
    {
      # revoke: account-status check in the transaction that closes a revoke-pending marker.
      Sid      = "AccountStatusRevokeCheck"
      Effect   = "Allow"
      Action   = ["dynamodb:ConditionCheckItem"]
      Resource = [local.devai_grant_account_status]
    },
    {
      # find-account: the email index row only.
      Sid      = "IdentityEmailIndexRead"
      Effect   = "Allow"
      Action   = ["dynamodb:GetItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["EMAIL#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # revoke: sets resolvedAt on the revoke-pending marker only.
      Sid      = "IdentityRevokePendingClose"
      Effect   = "Allow"
      Action   = ["dynamodb:UpdateItem"]
      Resource = [local.devai_grant_identity_table_arn]
      Condition = {
        "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["REVOKE_PENDING#*"] }
        Null                      = { "dynamodb:LeadingKeys" = "false" }
      }
    },
    {
      # find-account: the key that turns an email into its index key.
      Sid      = "EmailIndexKeyRead"
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [local.devai_grant_email_hmac_secret_glob]
    },
  ] : s if var.identity_lambda_identity_table_name != null]

  devai_grant_operator_boundary_document = {
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid      = "GrantTargetParamRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = [local.devai_grant_param_arn_pattern]
      },
      {
        Sid      = "AccountStatusGetUpdate"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
        Resource = [local.devai_grant_account_status]
      },
    ], local.devai_grant_identity_statements)
  }
}

resource "aws_iam_policy" "devai_grant_operator" {
  name   = "dev-platform-devai-grant-operator"
  path   = "/dev-boundary/"
  policy = jsonencode(local.devai_grant_operator_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

# ---- Identity Lambda permissions boundary (RPL-550). Ceiling for the Identity Lambda execution role only
# (environments/dev/identity-lambda, role policies are the source of truth). A new boundary, not imported. The shared
# dev-platform-lambda (U-10) and beta boundaries stay unchanged, so identity grants never widen them.
# Only a ceiling: effective rights are this document ∩ the role's inline policies. The identity root is NOT changed here.
# Identity table: no default name (Owner value). Null omits its ARN (fail closed); a set value adds exactly that table.
# SES: identity notify.ranikunlabs.com and its default configuration set dev-platform-beta-invite (ses-notify.tf), pinned
# to ses:FromAddress = verify@notify.ranikunlabs.com. No ses:SendRawEmail.
# Creating this policy is an administrator local apply of this root (Owner Gate). CI never applies this root.

locals {
  identity_lambda_ses_identity_arn          = "arn:aws:ses:${local.region}:${local.acct}:identity/notify.ranikunlabs.com"
  identity_lambda_ses_configuration_set_arn = "arn:aws:ses:${local.region}:${local.acct}:configuration-set/dev-platform-beta-invite"

  identity_lambda_dynamodb_arns = concat(
    [
      "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-account-status",
      "arn:aws:dynamodb:${local.region}:${local.acct}:table/dev-platform-identity-handoff",
    ],
    var.identity_lambda_identity_table_name == null ? [] : ["arn:aws:dynamodb:${local.region}:${local.acct}:table/${var.identity_lambda_identity_table_name}"],
  )

  identity_lambda_boundary_document = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "IdentityLogsOwnGroupWrite"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${local.region}:${local.acct}:log-group:/aws/lambda/ranikun-platform-dev-identity:*"]
      },
      {
        Sid      = "IdentityDynamoDbItemCeiling"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"]
        Resource = local.identity_lambda_dynamodb_arns
      },
      {
        Sid      = "IdentitySecretsRead"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = ["arn:aws:secretsmanager:${local.region}:${local.acct}:secret:ranikun/dev/identity/*"]
      },
      {
        Sid      = "IdentitySesSendFromVerifyOnly"
        Effect   = "Allow"
        Action   = ["ses:SendEmail"]
        Resource = [local.identity_lambda_ses_identity_arn, local.identity_lambda_ses_configuration_set_arn]
        Condition = {
          StringEquals = { "ses:FromAddress" = "verify@notify.ranikunlabs.com" }
        }
      },
    ]
  }
}

resource "aws_iam_policy" "identity_lambda" {
  name   = "dev-platform-identity-lambda"
  path   = "/dev-boundary/"
  policy = jsonencode(local.identity_lambda_boundary_document)

  lifecycle {
    prevent_destroy = true
  }
}

# ---- Adoption of the 8 live policies (administrator local plan and apply only). Import blocks never run from CI. -------
# Import executes only when an administrator applies this root after the Owner approves. Plan alone does not write state.

import {
  to = aws_iam_policy.publish["carelog"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
}
import {
  to = aws_iam_policy.deploy["carelog"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
}
import {
  to = aws_iam_policy.publish["finance"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
}
import {
  to = aws_iam_policy.deploy["finance"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
}
import {
  to = aws_iam_policy.publish["core"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
}
import {
  to = aws_iam_policy.deploy["core"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
}
import {
  to = aws_iam_policy.publish["gateway"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
}
import {
  to = aws_iam_policy.deploy["gateway"]
  id = "arn:aws:iam::${local.acct}:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
}
