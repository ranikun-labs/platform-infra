#!/usr/bin/env bash
# Summarize a saved Terraform plan (terraform show -json output) and enforce the DEV apply gate.
#
# Usage: plan_destroy_gate.sh PLAN_JSON
# Env:
#   DESTROY_POLICY  block  -> exit 1 when any resource is deleted or replaced (replace = delete + create)
#                   report -> print the counts only, always exit 0 (used for pull request plans)
#   NAT_FREE        true   -> also require the NAT-free DEV shape: no NAT gateway, NAT EIP, or private egress route
#                             planned, and Aurora at 0 ACU with 300 seconds auto-pause
#
# Prints resource counts and action names only. Never prints addresses, attribute values, or tfvars.
set -euo pipefail

plan_json=${1:?usage: plan_destroy_gate.sh PLAN_JSON}
policy=${DESTROY_POLICY:-block}
nat_free=${NAT_FREE:-false}

case "$policy" in block|report) ;; *) echo "DESTROY_POLICY must be block or report" >&2; exit 2 ;; esac
case "$nat_free" in true|false) ;; *) echo "NAT_FREE must be true or false" >&2; exit 2 ;; esac

counts=$(jq -r '
  [.resource_changes[]? | select((.change.actions | join(" -> ")) != "no-op" and (.change.actions | join(" -> ")) != "read")]
  | group_by(.change.actions | join(" -> "))
  | map("\(.[0].change.actions | join(" -> "))=\(length)")
  | if length == 0 then "Resource actions: none" else "Resource actions: " + join(", ") end
' "$plan_json")

destructive=$(jq -r '
  [.resource_changes[]? | select((.change.actions // []) | index("delete") != null)] | length
' "$plan_json")

echo "$counts"
echo "Destructive changes (delete or replace): $destructive"
jq -r '
  [.resource_changes[]? | select((.change.actions // []) | index("delete") != null) | .type]
  | group_by(.) | map("  \(.[0]): \(length)") | .[]
' "$plan_json"

if [[ "$nat_free" == true ]]; then
  jq -e '
    ([.planned_values.root_module.resources[]? |
      select(.address == "aws_rds_cluster.database") |
      .values.serverlessv2_scaling_configuration[0] |
      select(.min_capacity == 0 and .seconds_until_auto_pause == 300)] | length == 1)
    and
    ([.planned_values.root_module.resources[]? |
      select(.type == "aws_nat_gateway" or .type == "aws_eip" or .address == "aws_route.private_egress[0]")] | length == 0)
  ' "$plan_json" >/dev/null || {
    echo 'NAT-free DEV shape check failed: planned NAT resources or Aurora capacity do not match live.' >&2
    exit 1
  }
  echo 'NAT-free DEV shape verified: no NAT gateway, NAT EIP, or private egress route; Aurora 0 ACU / 300 seconds.'
fi

if [[ "$policy" == block && "$destructive" -gt 0 ]]; then
  echo "Blocked: plan deletes or replaces $destructive resource(s). Re-run with allow_destroy only after a reviewed, one-off decision." >&2
  exit 1
fi
