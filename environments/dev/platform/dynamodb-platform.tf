# DEV DynamoDB physical tables for the platform auth contract (design: platform-v2-auth-contract.md §17.2).
# Names are <env>-platform-<name> with env = dev. IAM grants live in core-dynamodb-iam.tf, not here.
# On-demand, AWS-owned key (no customer KMS key, DEC-117). Per-table max request units are NOT set:
# the contract leaves those numbers to Owner/operations (M-14), so they stay at the provider default.

locals {
  platform_table_env = "dev"
}

# §17.2.a — one row per account. No TTL and no deletion path: WITHDRAWN rows and revocation markers must never vanish.
resource "aws_dynamodb_table" "account_status" {
  name                        = "${local.platform_table_env}-platform-account-status"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "accountId"
  deletion_protection_enabled = true

  attribute {
    name = "accountId"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }
}

# §17.2.b — one-time handoff nonces. PITR off (restoring would revive consumed nonces). TTL cleans up.
resource "aws_dynamodb_table" "identity_handoff" {
  name         = "${local.platform_table_env}-platform-identity-handoff"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "nonceHash"

  attribute {
    name = "nonceHash"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = false
  }
}

# §17.2.c — OAuth adapter state (tokens, grants, codes, sessions, interactions) in one table.
# GSIs are sparse by attribute presence: grantId on token rows, uid/userCode on Interaction/Session rows only.
resource "aws_dynamodb_table" "oauth_state" {
  name                        = "${local.platform_table_env}-platform-oauth-state"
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

  attribute {
    name = "userCode"
    type = "S"
  }

  global_secondary_index {
    name            = "grantId-index"
    hash_key        = "grantId"
    projection_type = "KEYS_ONLY"
  }

  global_secondary_index {
    name            = "uid-index"
    hash_key        = "uid"
    projection_type = "ALL"
  }

  global_secondary_index {
    name            = "userCode-index"
    hash_key        = "userCode"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}

# §17.2.d — session revocation markers. pendingRevoke exists only while PENDING, so pending-revoke-index is sparse.
resource "aws_dynamodb_table" "snapshot_session_revocation" {
  name                        = "${local.platform_table_env}-platform-snapshot-session-revocation"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "accountId"
  range_key                   = "sid"
  deletion_protection_enabled = true

  attribute {
    name = "accountId"
    type = "S"
  }

  attribute {
    name = "sid"
    type = "S"
  }

  attribute {
    name = "pendingRevoke"
    type = "S"
  }

  attribute {
    name = "revokedAt"
    type = "N"
  }

  global_secondary_index {
    name            = "pending-revoke-index"
    hash_key        = "pendingRevoke"
    range_key       = "revokedAt"
    projection_type = "KEYS_ONLY"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}
