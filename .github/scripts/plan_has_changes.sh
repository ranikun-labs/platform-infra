#!/usr/bin/env bash
# Decide whether a saved Terraform plan changes anything, from its `terraform show -json` output.
#
# Usage: plan_has_changes.sh PLAN_JSON
# Prints exactly one line: "true" or "false". Decided per resource_changes entry and per output_changes entry.
#   true  -> a resource whose actions are not no-op/read (create, update, delete, replace),
#            OR a resource with previous_address set (a moved block; state changes even with no-op actions),
#            OR a resource with change.importing set (an import; state changes even with no-op actions),
#            OR an output whose actions are not no-op/read.
#   false -> none of the above. The caller then skips the apply job.
#
# Intentionally skipped: resource_drift. Drift is what changed outside Terraform and does not change the plan itself.
# A drift-only plan (no resource_changes/output_changes entries that count) returns false. Do not "fix" this without
# a reviewed decision: applying a drift-only plan would not reconcile the drift anyway.
# Output-only changes count as changes on purpose: applying them updates the state outputs, so they still need the gate.
# Fail-closed: invalid JSON makes jq exit non-zero, so the caller's plan step fails and no apply job runs.
# Prints no attribute names or values.
set -euo pipefail

plan_json=${1:?usage: plan_has_changes.sh PLAN_JSON}

jq -r '
  ([(.resource_changes // [])[]
      | select((.change.actions != ["no-op"] and .change.actions != ["read"])
               or (.previous_address != null)
               or (.change.importing != null))]
   + [(.output_changes // {}) | to_entries[] | .value
      | select(.actions != ["no-op"] and .actions != ["read"])])
  | if length > 0 then "true" else "false" end
' "$plan_json"
