# DEV DynamoDB physical tables for the platform auth contract (design: platform-v2-auth-contract.md §17.2).
# Names are <env>-platform-<name> with env = dev. IAM grants live in core-dynamodb-iam.tf, not here.
# On-demand, AWS-owned key (no customer KMS key, DEC-117). Every table and GSI has an on-demand max-units cap (M-14).
#
# Cap sizing (DEV start values, to be tuned by measurement):
#   read  100 RRU/s  = 1 strongly consistent 4 KB read per second per unit, about 4x the expected DEV MCP verification rate
#   write  20 WRU/s  = 1 KB writes per second; transactions cost 2x units (refresh TransactWriteItems), GSI writes add units
# A cap that is too low returns ThrottlingException, which the service maps to 503 fail-closed (§17.5). Keep it above
# expected peaks. The caps are a cost ceiling, not a traffic estimate. No alarms are added in this change.
# Cost (ap-northeast-2, AWS Pricing API 2026-12-10): read 0.1355 USD per 1M RRU (SKU CA48KP239QD7), write 0.68 USD per 1M WRU
# (SKU CRY85JPX766T), standard storage 0.27075 USD per GB-month (SKU ZM3FKKWKS69Q), PITR storage 0.2166 USD per GB-month
# (SKU FQAF3AP3N2CA). Caps only bound spend; you pay for units actually consumed. Typical DEV: well under 1 USD/month.
# Worst case, all 8 caps (4 tables + 4 GSIs) saturated for 30 days: about 563 USD/month (see the cost note in the PR).
locals {
  platform_table_env = "dev"
  platform_on_demand_max = {
    read  = 100
    write = 20
  }
}

# §17.2.a — one row per account. No TTL and no deletion path: WITHDRAWN rows and revocation markers must never vanish.
resource "aws_dynamodb_table" "account_status" {
  name         = "${local.platform_table_env}-platform-account-status"
  billing_mode = "PAY_PER_REQUEST"
  on_demand_throughput {
    max_read_request_units  = local.platform_on_demand_max.read
    max_write_request_units = local.platform_on_demand_max.write
  }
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
  on_demand_throughput {
    max_read_request_units  = local.platform_on_demand_max.read
    max_write_request_units = local.platform_on_demand_max.write
  }
  hash_key = "nonceHash"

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

# RPL-448 M-20 1차 분할 (§17.2.c.1): sparse GSI revoke-retry-index on oauth-state. Default OFF.
# When false, no attribute definition and no index is planned, so the table stays exactly as on main.
# Only RevokeRetry marker rows carry retryPending and nextAt (§17.2.c). The schedule and its
# alarms are NOT in this switch: see revoke-retry-schedule.tf (2차).
variable "m20_revoke_retry_enabled" {
  description = "RPL-448 M-20 1차: adds the sparse revoke-retry-index GSI on oauth-state (§17.2.c.1). Default false. Off plans no change."
  type        = bool
  default     = false
}

locals {
  m20_revoke_retry_index_name = "revoke-retry-index"
  # Attributes used by the GSI keys. Defined only when the index exists, since DynamoDB rejects unused attribute definitions.
  m20_revoke_retry_attributes = var.m20_revoke_retry_enabled ? {
    retryPending = "S"
    nextAt       = "N"
  } : {}
}

# §17.2.c — OAuth adapter state (tokens, grants, codes, sessions, interactions) in one table.
# GSIs are sparse by attribute presence: grantId on token rows, uid/userCode on Interaction/Session rows only.
resource "aws_dynamodb_table" "oauth_state" {
  # Read cap reasoning (M-14). Each MCP request reads oauth-state about 2 RRU (token row + grant row, §17.6), so a 100 RRU/s
  # cap allows about 50 MCP requests/s before requests fail closed with 503 (§17.5). Reads over 4 KB cost extra RRU, so the
  # effective limit is lower for large token rows. DEV expected load is far below this. The U-10 test load is UNKNOWN and must
  # be checked against 50 req/s. If it is higher, raise max_read_request_units only: a higher cap does not add cost by itself,
  # worst case at a 200 RRU/s cap adds about 35 USD/month more (one table saturated for 30 days).
  name         = "${local.platform_table_env}-platform-oauth-state"
  billing_mode = "PAY_PER_REQUEST"
  on_demand_throughput {
    max_read_request_units  = local.platform_on_demand_max.read
    max_write_request_units = local.platform_on_demand_max.write
  }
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

  dynamic "attribute" {
    for_each = local.m20_revoke_retry_attributes
    content {
      name = attribute.key
      type = attribute.value
    }
  }

  global_secondary_index {
    name            = "grantId-index"
    hash_key        = "grantId"
    projection_type = "KEYS_ONLY"
    on_demand_throughput {
      max_read_request_units  = local.platform_on_demand_max.read
      max_write_request_units = local.platform_on_demand_max.write
    }
  }

  global_secondary_index {
    name            = "uid-index"
    hash_key        = "uid"
    projection_type = "ALL"
    on_demand_throughput {
      max_read_request_units  = local.platform_on_demand_max.read
      max_write_request_units = local.platform_on_demand_max.write
    }
  }

  global_secondary_index {
    name            = "userCode-index"
    hash_key        = "userCode"
    projection_type = "ALL"
    on_demand_throughput {
      max_read_request_units  = local.platform_on_demand_max.read
      max_write_request_units = local.platform_on_demand_max.write
    }
  }

  # M-20 1차: sparse (only RevokeRetry markers carry retryPending). KEYS_ONLY per §17.2.c.
  dynamic "global_secondary_index" {
    for_each = var.m20_revoke_retry_enabled ? [local.m20_revoke_retry_index_name] : []
    content {
      name            = global_secondary_index.value
      hash_key        = "retryPending"
      range_key       = "nextAt"
      projection_type = "KEYS_ONLY"
      on_demand_throughput {
        max_read_request_units  = local.platform_on_demand_max.read
        max_write_request_units = local.platform_on_demand_max.write
      }
    }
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
  name         = "${local.platform_table_env}-platform-snapshot-session-revocation"
  billing_mode = "PAY_PER_REQUEST"
  on_demand_throughput {
    max_read_request_units  = local.platform_on_demand_max.read
    max_write_request_units = local.platform_on_demand_max.write
  }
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
    on_demand_throughput {
      max_read_request_units  = local.platform_on_demand_max.read
      max_write_request_units = local.platform_on_demand_max.write
    }
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}
