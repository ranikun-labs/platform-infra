#!/usr/bin/env bash
# Decide whether a saved Terraform plan changes anything, from its `terraform show -json` output.
#
# Usage: plan_has_changes.sh PLAN_JSON
# Prints exactly one line: "true" or "false".
#   true  -> at least one resource or output change action is not no-op/read (create, update, delete, replace).
#   false -> every resource and output is no-op or read. The caller then skips the apply job.
#
# Output-only changes count as changes on purpose: applying them updates the state outputs, so they still need the gate.
# Fail-closed: invalid JSON makes jq exit non-zero, so the caller's plan step fails and no apply job runs.
# Prints no attribute names or values.
set -euo pipefail

plan_json=${1:?usage: plan_has_changes.sh PLAN_JSON}

jq -r '
  ([(.resource_changes // [])[] | .change.actions]
   + [(.output_changes // {}) | to_entries[] | .value.actions])
  | map(select(. != ["no-op"] and . != ["read"]))
  | if length > 0 then "true" else "false" end
' "$plan_json"
