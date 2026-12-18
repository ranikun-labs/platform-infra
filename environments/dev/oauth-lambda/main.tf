# DEV OAuth Lambda foundation (RPL-447, Draft): execution role, least-privilege policies and the OAuth state table.
# Source of requirements: oh-my-ai server/deploy/OAUTH-LAMBDA.md (commit 7db9d3bf) and server/oauth/*.mjs at that commit. Where they differ, the code wins (see README).
#
# What this root does NOT create: the Lambda function, its log group and the code package. server/deploy/oauth-lambda-deploy.sh creates those
# (function name dev-platform-oauth, log group, tags) and refuses to run unless the role named below already exists with the tag RanikunRuntime=password-dev.
# No Function URL and no API Gateway route here: the public path (custom domain) is a follow-up that needs the function to exist first.
# API Gateway rate limiting is owned by the operations session under RPL-450 and is intentionally not set here.
#
# Nothing is created for the role while oauth_lambda_enabled is false. Apply, SSM parameter values and deploy are Owner gates.
# Write ownership: this role never writes the Identity table and never gets PutItem on the account status or handoff tables.

locals {
  on            = var.oauth_lambda_enabled ? 1 : 0
  function_name = "dev-platform-oauth" # pinned by oauth-lambda-deploy.sh; the script rejects any other name
  role_name     = "${local.function_name}-exec"
  runtime_tag   = "password-dev" # pinned by oauth-lambda-deploy.sh (OAUTH_TAG_VALUE); the script refuses a role without it

  consent_table_name = coalesce(var.consent_table_name, var.oauth_state_table_name)
  consent_separate   = local.consent_table_name != var.oauth_state_table_name

  ddb = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table"
  table_arn = {
    state          = "${local.ddb}/${var.oauth_state_table_name}"
    consent        = "${local.ddb}/${local.consent_table_name}"
    account_status = "${local.ddb}/${var.account_status_table_name}"
    handoff        = "${local.ddb}/${var.handoff_table_name}"
  }

  log_arn = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:/aws/lambda/${local.function_name}"

  ssm_arn_prefix = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/"
  ssm_param_arns = [
    "${local.ssm_arn_prefix}${trimprefix(coalesce(var.oauth_provider_jwk_param_name, "unset-jwk"), "/")}",
    "${local.ssm_arn_prefix}${trimprefix(coalesce(var.oauth_cookie_keys_param_name, "unset-cookie"), "/")}",
  ]

  # Key prefixes per table, from OAUTH-LAMBDA.md section 3 A-1 checked against the code at 7db9d3bf.
  # LoginOnce# is intentionally absent: DEC-168 removed it and no runtime code touches it.
  token_prefixes = [
    "AccessToken#*", "RefreshToken#*", "AuthorizationCode#*", "Grant#*", "RevokeRetry#*", "RevokedChain#*",
    "Session#*", "Interaction#*", "LoginInteraction#*", "DisconnectInteraction#*", "DisconnectOp#*",
  ]
  consent_prefixes = ["Consent#*", "AuthTx#*", "ClientEpoch#*"]
}

# ---- State table (token, grant, session, consent in one table by default). Key pk only; ttl is cleanup, never a decision input.
resource "aws_dynamodb_table" "oauth_state" {
  # Independent of oauth_lambda_enabled: switching the role off must never plan a destroy of this table.
  count                       = var.create_oauth_state_table ? 1 : 0
  name                        = var.oauth_state_table_name
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  deletion_protection_enabled = true

  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "grantId"
    type = "S"
  }
  attribute {
    name = "uid"
    type = "S"
  }

  # cleanupGrantTokens queries by grantId and reads only the key. KEYS_ONLY is enough.
  global_secondary_index {
    name            = "grantId-index"
    hash_key        = "grantId"
    projection_type = "KEYS_ONLY"
  }
  # Required: oidc-provider Session.findByUid reads payload, so the whole item is projected. userCode-index is excluded (no device flow).
  # revoke-retry-index is NOT created: the scheduled drain is not wired into the handler yet (OAUTH-LAMBDA.md E18). Add it with the drain.
  global_secondary_index {
    name            = "uid-index"
    hash_key        = "uid"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
  point_in_time_recovery {
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
  lifecycle {
    prevent_destroy = true
  }
}

# Separate consent table, only when the Owner splits it from the state table. Same key shape, no indexes (Consent#, AuthTx#, ClientEpoch# are key lookups).
resource "aws_dynamodb_table" "consent" {
  count                       = var.create_consent_table ? 1 : 0
  name                        = local.consent_table_name
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  deletion_protection_enabled = true

  attribute {
    name = "pk"
    type = "S"
  }
  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
  point_in_time_recovery {
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = local.consent_separate
      error_message = "create_consent_table needs consent_table_name different from oauth_state_table_name. With one shared table the consent records live in the state table."
    }
  }
}

# ---- Execution role
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "oauth" {
  count                = local.on
  name                 = local.role_name
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.permissions_boundary_arn
  tags                 = { RanikunRuntime = local.runtime_tag }

  lifecycle {
    precondition {
      condition     = var.oauth_provider_jwk_param_name != null && var.oauth_cookie_keys_param_name != null
      error_message = "oauth_provider_jwk_param_name and oauth_cookie_keys_param_name are Owner values with no default. The function cannot start without the two SSM parameter names."
    }
    precondition {
      condition     = var.oauth_provider_jwk_param_name != var.oauth_cookie_keys_param_name
      error_message = "The provider key and the cookie keys must be two different SSM parameters."
    }
  }
}

# One inline policy per concern. No Scan, BatchWrite, wildcard resource, ssm:*, kms:* or IAM action anywhere.
# dynamodb:TransactWriteItems is not an IAM action; a transaction is authorized per item by PutItem, UpdateItem, DeleteItem and ConditionCheckItem.
# OAUTH-LAMBDA.md lists it in a draft JSON; it is left out here (same finding as the RPL-446 root, AWS Service Authorization Reference).
data "aws_iam_policy_document" "logs" {
  statement {
    sid       = "LogsOwnGroupOnly"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_arn}:*"]
  }
}

# Token, grant, session and interaction items. DeleteItem is needed (Session#, Interaction#, DisconnectInteraction#, tokens).
# UNKNOWN: whether dynamodb:LeadingKeys is evaluated for every item of a TransactWriteItems call. If it is not, the prefix limit is not enforced for transactions
# and this statement is wider than it reads. Confirm against a real DEV call before relying on it (README).
data "aws_iam_policy_document" "state_items" {
  statement {
    sid       = "OAuthStateItemOps"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:ConditionCheckItem"]
    resources = [local.table_arn.state]
    condition {
      test     = "ForAllValues:StringLike"
      variable = "dynamodb:LeadingKeys"
      values   = local.token_prefixes
    }
  }
}

# Consent records, authorization transactions and client epochs. The code sends Get, Update and ConditionCheck only (no Put, no Delete).
data "aws_iam_policy_document" "consent_items" {
  statement {
    sid       = "OAuthConsentItemOps"
    actions   = ["dynamodb:GetItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"]
    resources = [local.table_arn.consent]
    condition {
      test     = "ForAllValues:StringLike"
      variable = "dynamodb:LeadingKeys"
      values   = local.consent_prefixes
    }
  }
}

# Index queries cannot be narrowed by LeadingKeys. The code skips Grant# and RevokeRetry# items itself (dynamo-adapter cleanupGrantTokens).
data "aws_iam_policy_document" "state_indexes" {
  statement {
    sid       = "OAuthStateIndexQuery"
    actions   = ["dynamodb:Query"]
    resources = ["${local.table_arn.state}/index/grantId-index", "${local.table_arn.state}/index/uid-index"]
  }
}

# Read only plus the ConditionCheck inside the code-issue transaction (mcpRevokedAfter). No write on this table.
data "aws_iam_policy_document" "account_status" {
  statement {
    sid       = "AccountStatusReadAndCheck"
    actions   = ["dynamodb:GetItem", "dynamodb:ConditionCheckItem"]
    resources = [local.table_arn.account_status]
  }
}

# One-time consume of the login and disconnect handoff. Core (Identity) writes the item; OAuth only marks it consumed.
data "aws_iam_policy_document" "handoff" {
  statement {
    sid       = "HandoffConsumeOnly"
    actions   = ["dynamodb:UpdateItem"]
    resources = [local.table_arn.handoff]
  }
}

data "aws_iam_policy_document" "ssm" {
  statement {
    sid       = "ReadTwoOAuthKeyParametersOnly"
    actions   = ["ssm:GetParameter"]
    resources = local.ssm_param_arns
  }
}

data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "DecryptOAuthKeyParametersOnly"
    actions   = ["kms:Decrypt"]
    resources = [coalesce(var.ssm_kms_key_arn, "arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/unset")]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "logs" {
  count  = local.on
  name   = "logs"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.logs.json
}

resource "aws_iam_role_policy" "state_items" {
  count  = local.on
  name   = "dynamodb-oauth-state"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.state_items.json
}

resource "aws_iam_role_policy" "consent_items" {
  count  = local.on
  name   = "dynamodb-oauth-consent"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.consent_items.json
}

resource "aws_iam_role_policy" "state_indexes" {
  count  = local.on
  name   = "dynamodb-oauth-state-indexes"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.state_indexes.json
}

resource "aws_iam_role_policy" "account_status" {
  count  = local.on
  name   = "dynamodb-account-status-read"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.account_status.json
}

resource "aws_iam_role_policy" "handoff" {
  count  = local.on
  name   = "dynamodb-handoff-consume"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.handoff.json
}

resource "aws_iam_role_policy" "ssm" {
  count  = local.on
  name   = "ssm-key-parameters"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.ssm.json
}

resource "aws_iam_role_policy" "kms" {
  count  = var.oauth_lambda_enabled && var.ssm_kms_key_arn != null ? 1 : 0
  name   = "kms-decrypt-key-parameters"
  role   = one(aws_iam_role.oauth[*].id)
  policy = data.aws_iam_policy_document.kms.json
}
