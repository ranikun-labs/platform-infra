# Pinned DEV input, committed on purpose. Passed LAST by the DEV plan action (and scripts/dev-terraform),
# so it overrides any secret tfvars. Config values only. Never put secrets here.
idle_scale_to_zero_enabled = true
notify_ses_enabled         = true
# RPL-537: DevAI V0.1 launch domain (Owner decision relayed 2026-12-17). Exact origin, not a secret.
devai_fe_origin = "https://devai.ranikunlabs.com"
# RPL-446: DevAI V0.1 DEV entry points, step 1 of the README enablement order (certificates pending).
# Creates the api/oauth/mcp HTTP APIs, their ACM certificates and the MCP execution role. No routes, no custom
# domains until the certificates are ISSUED and *_certificate_issued is set in a later change.
# u10_lambda_roles_enabled is a whole-map override: keep oauth = true (current value) and add mcp_resource.
devai_api_domains_enabled = true
devai_mcp_domains_enabled = true
# RPL-446: ACM certificates for api.devai and mcp.devai confirmed ISSUED on 2026-12-19 (step 2: custom domains and API mappings on). Not a secret.
devai_certificate_issued     = true
devai_mcp_certificate_issued = true
u10_lambda_roles_enabled = {
  oauth        = true
  mcp_resource = true
}
# RPL-523 / RPL-521: OAuth and MCP routes on the approved DEV functions. Booleans only: the function ARNs are built in
# Terraform from aws_region and aws_account_id, so no account ID is committed. Needs the entry-point masters above.
devai_oauth_route_enabled = true
devai_mcp_route_enabled   = true
# RPL-448: finish token revocations that failed, every 15 minutes. One apply creates the index, the grant, the schedule
# (running) and the alarms. Merge and apply only after the OAuth function with the scheduled entry is deployed with its
# switch off; then turn the server switch on (docs/runbooks/dev-oauth-revoke-retry.md). Alarms send no notification yet.
m20_revoke_retry_enabled          = true
m20_revoke_retry_schedule_enabled = true
m20_revoke_retry_schedule_active  = true
# RPL-557 / RPL-537: operator role for the Dev AI CLI (grant, revoke, suspend, withdraw one account). The trusted SSO role,
# boundary and secret ARN hold account-specific values, so the plan reads them from AWS and they are not written here.
# Apply release-boundaries first (README "DEVAI grant operator role").
devai_grant_operator_enabled             = true
devai_grant_operator_identity_table_name = "dev-platform-identity"
# RPL-647 step 1: alias live versions (publish first; numbers checked against the published code fingerprint, fix here if they differ).
# Creates the alias only; the public route stays on $LATEST (route switch is a separate step 2 PR).
devai_oauth_live_alias_version = 2
devai_mcp_live_alias_version   = 1
# RPL-636: the Gateway execution role may also read one SSM parameter (gateway-internal). Boolean only: the boundary and
# parameter ARNs are built in Terraform. The old secret stays readable for rollback. Not a secret.
gateway_execution_ssm_enabled = true
# RPL-636: the Gateway container reads PLATFORM_GATEWAY_INTERNAL_SECRET from SSM (/ranikun/dev/shared/gateway-internal).
# Only that one valueFrom changes; the old Secrets Manager secret stays in gateway_runtime.secrets for rollback.
# Plan: one Gateway baseline task definition replacement (shown as add 1, change 0, destroy 1; skip_destroy keeps the old revision in AWS).
# The running service does not change until the next Gateway release (td-source=release) takes the new baseline.
gateway_internal_from_ssm_enabled = true
# RPL-633: public document hub web routes (17 routes, web alias only). Merge only after every §12.2 condition of the document hub
# contract is confirmed (runbook dev-document-hub-apply-and-restore.md §2) and the Owner public approval. Merge = plan and apply.
# Expected plan: add 35, change 0, destroy 0 (code count, not a real plan). Closing needs the exact-address approval path.
document_hub_web_routes_enabled = true
