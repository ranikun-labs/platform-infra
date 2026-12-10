# Core ECS task role: DynamoDB identity policy (design: platform-v2-auth-contract.md §17.3, U-10).
# Used as the inline identity policy (app_policy_json). The permissions boundary ceiling is in release-boundaries.
# Allow-list only: any action or table not listed here is implicitly denied (no oauth-state access, no Scan,
# no Delete, no Query on the base tables, no PartiQL/batch/transaction actions).
# Table ARNs are built from the Terraform-created table names, so nothing is hand-typed (§17.1).

locals {
  core_table_arn_prefix = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table"

  core_account_status_arn       = "${local.core_table_arn_prefix}/${aws_dynamodb_table.account_status.name}"
  core_identity_handoff_arn     = "${local.core_table_arn_prefix}/${aws_dynamodb_table.identity_handoff.name}"
  core_snapshot_revocation_arn  = "${local.core_table_arn_prefix}/${aws_dynamodb_table.snapshot_session_revocation.name}"
  core_pending_revoke_index_arn = "${local.core_snapshot_revocation_arn}/index/pending-revoke-index"

  core_dynamodb_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        # §17.3: GetItem (ConsistentRead is an app rule), PutItem (create row), UpdateItem (conditional, monotonic markers).
        # No DeleteItem, no Query, no Scan on this table.
        Sid      = "AccountStatusReadWrite"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = [local.core_account_status_arn]
      },
      {
        # §17.3: PutItem only. Core writes nonces; the OAuth Lambda consumes them.
        Sid      = "IdentityHandoffPutOnly"
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem"]
        Resource = [local.core_identity_handoff_arn]
      },
      {
        # §17.3: GetItem (issuance check §7.1), UpdateItem (PENDING -> DONE, conditional).
        Sid      = "SnapshotRevocationReadUpdate"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
        Resource = [local.core_snapshot_revocation_arn]
      },
      {
        # §17.4: Query on the sparse PENDING index only. Base-table Query stays denied.
        Sid      = "SnapshotPendingRevokeQueryOnly"
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = [local.core_pending_revoke_index_arn]
      },
      {
        # account-status has no TTL by contract (§17.2.a), so Core must never write ttl there.
        # identity-handoff (PutItem, §17.2.b) and snapshot-session-revocation (PENDING->DONE, §17.2.d) DO write ttl,
        # so they are intentionally not covered by this Deny.
        # Limitation: dynamodb:Attributes only blocks writes that name ttl; it cannot check the value.
        Sid       = "DenyTtlAttributeWritesAccountStatus"
        Effect    = "Deny"
        Action    = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource  = [local.core_account_status_arn]
        Condition = { "ForAnyValue:StringEquals" = { "dynamodb:Attributes" = ["ttl"] } }
      },
    ]
  }

  core_dynamodb_policy_json = jsonencode(local.core_dynamodb_policy)
}

# The Core task permissions boundary is NOT managed here. It lives in environments/dev/release-boundaries (admin-only root)
# and is passed in as core_task_permissions_boundary_arn (variables.tf). Only the identity policy is defined in this root.
output "core_dynamodb_identity_policy_json" {
  description = "Inline identity policy for the Core task role (U-10). Reviewed in plan and tests; not a secret."
  value       = local.core_dynamodb_policy_json
}
