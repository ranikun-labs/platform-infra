#!/usr/bin/env bash
# Summarize a saved Terraform plan (terraform show -json output) and enforce the DEV apply gate.
#
# Usage: plan_destroy_gate.sh PLAN_JSON [EXACT_ADDRESS...]
#   EXACT_ADDRESS  optional. Allows one planned resource whose action is exactly ["delete"] at that exact address.
#                  Replace, other addresses, wildcards and prefixes stay blocked; an address that is not a planned
#                  delete-only change fails the gate. Used by scripts/dev-terraform only; CI passes no addresses.
# Env:
#   DESTROY_POLICY  block  -> exit 1 when any resource is deleted or replaced (replace = delete + create), except
#                             task-definition replaces with skip_destroy true on both sides (nothing deleted in AWS)
#                   report -> print the counts only, always exit 0 (used when allow_destroy is true)
#   NAT_FREE        true   -> also require the NAT-free DEV shape: no NAT gateway, NAT EIP, or private egress route
#                             planned, and Aurora at 0 ACU with 900 seconds auto-pause
#
# Prints, per changed resource, its address, its action and the NAMES of changed attributes. Never prints attribute
# values, before/after data, or tfvars. Addresses are printed; plan text is not.
set -euo pipefail

plan_json=${1:?usage: plan_destroy_gate.sh PLAN_JSON}
policy=${DESTROY_POLICY:-block}
nat_free=${NAT_FREE:-false}

case "$policy" in block|report) ;; *) echo "DESTROY_POLICY must be block or report" >&2; exit 2 ;; esac
case "$nat_free" in true|false) ;; *) echo "NAT_FREE must be true or false" >&2; exit 2 ;; esac

allowed=("${@:2}")
for addr in ${allowed[@]+"${allowed[@]}"}; do
  case "$addr" in ''|*'*'*) echo 'Allowed delete address must be an exact, non-empty address without wildcards' >&2; exit 2 ;; esac
  [[ $addr != *[[:cntrl:]]* ]] || { echo 'Allowed delete address contains a control character' >&2; exit 2; }
  # Terraform resource addresses start with a letter or underscore. This also keeps values such as -e out of jq options.
  [[ $addr =~ ^[A-Za-z_] ]] || { echo 'Allowed delete address must start with a Terraform resource type' >&2; exit 2; }
done
# Addresses go to jq on NUL-delimited stdin, never as command-line arguments, so no value can be read as a jq option.
if ((${#allowed[@]})); then
  allow_json=$(printf '%s\0' "${allowed[@]}" | jq -Rs 'split("\u0000")[:-1]')
else
  allow_json='[]'
fi

# Narrow exemption (one jq definition, shared by every query below): a task-definition replace, i.e. exactly the
# actions {create, delete}, with skip_destroy strictly true on BOTH before and after, deletes nothing in AWS
# (skip_destroy keeps the old revision). Any other shape (type, action set, false/missing/null/non-boolean) stays destructive.
td_exempt_def='
  def td_skip_destroy_replace:
    .type == "aws_ecs_task_definition"
    and ((.change.actions // []) | sort) == ["create", "delete"]
    and (((.change.before // {}).skip_destroy) == true)
    and (((.change.after // {}).skip_destroy) == true);
  # Explicit allowance: exactly one address from $allow, with the action list exactly ["delete"]. Never a replace.
  # A deposed object (deposed != null) is never covered: only the current object of an exact address may be deleted.
  def allowed_delete_address:
    . as $r | (.deposed == null) and (.change.actions == ["delete"]) and any($allow[]; . == $r.address);
'

# One line per changed resource: address, action, and the NAMES of attributes whose value differs.
# Values (before/after) are never printed.
jq -r --argjson allow "$allow_json" "$td_exempt_def"'
  [.resource_changes[]? | . as $r
    | ($r.change.actions | join(" -> ")) as $action
    | select($action != "no-op" and $action != "read")
    | ($r.change.before // {}) as $b
    | ($r.change.after // {}) as $a
    | [(($b | keys) + ($a | keys)) | unique[] as $k
        | select(($b | getpath([$k])) != ($a | getpath([$k]))) | $k] as $changed
    | "\($r.address) | \($action) | changed attributes: \(if ($changed | length) == 0 then "(none reported)" else ($changed | join(", ")) end)\(if ($r | td_skip_destroy_replace) then " | exempt: skip_destroy replace" else "" end)\(if ($r | allowed_delete_address) then " | exempt: explicit delete allowance" else "" end)"
  ] | if length == 0 then "No resource changes." else .[] end
' "$plan_json"

counts=$(jq -r '
  [.resource_changes[]? | select((.change.actions | join(" -> ")) != "no-op" and (.change.actions | join(" -> ")) != "read")]
  | group_by(.change.actions | join(" -> "))
  | map("\(.[0].change.actions | join(" -> "))=\(length)")
  | if length == 0 then "Resource actions: none" else "Resource actions: " + join(", ") end
' "$plan_json")

destructive=$(jq -r --argjson allow "$allow_json" "$td_exempt_def"'
  [.resource_changes[]? | select((.change.actions // []) | index("delete") != null)
    | select((td_skip_destroy_replace) | not)
    | select((allowed_delete_address) | not)] | length
' "$plan_json")

exempt=$(jq -r --argjson allow "$allow_json" "$td_exempt_def"'
  [.resource_changes[]? | select(td_skip_destroy_replace)] | length
' "$plan_json")

echo "$counts"
echo "Destructive changes (delete or replace): $destructive"
echo "Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): $exempt"

if ((${#allowed[@]})); then
  # Every allowed address must be a planned delete-only change, or the allowance is stale or mistyped.
  missing=$(jq -r --argjson allow "$allow_json" '
    $allow[] as $a
    | select(([.resource_changes[]? | select(.address == $a and .deposed == null and (.change.actions == ["delete"]))] | length) != 1)
    | $a
  ' "$plan_json")
  if [[ -n $missing ]]; then
    while IFS= read -r addr; do
      printf 'Allowed delete address is not a planned delete-only change: %s\n' "$addr" >&2
    done <<< "$missing"
    exit 1
  fi
  echo "Explicitly allowed deletes (exact address, delete only): ${#allowed[@]}"
  for addr in "${allowed[@]}"; do echo "Allowed delete address: $addr"; done
fi

if [[ "$nat_free" == true ]]; then
  jq -e '
    ([.planned_values.root_module.resources[]? |
      select(.address == "aws_rds_cluster.database") |
      .values.serverlessv2_scaling_configuration[0] |
      select(.min_capacity == 0 and .seconds_until_auto_pause == 900)] | length == 1)
    and
    ([.planned_values.root_module.resources[]? |
      select(.type == "aws_nat_gateway" or .type == "aws_eip" or .address == "aws_route.private_egress[0]")] | length == 0)
  ' "$plan_json" >/dev/null || {
    echo 'NAT-free DEV shape check failed: planned NAT resources or Aurora capacity do not match live.' >&2
    exit 1
  }
  echo 'NAT-free DEV shape verified: no NAT gateway, NAT EIP, or private egress route; Aurora 0 ACU / 900 seconds.'
fi

if [[ "$policy" == block && "$destructive" -gt 0 ]]; then
  echo "Blocked: plan deletes or replaces $destructive resource(s). Re-run with allow_destroy only after a reviewed, one-off decision." >&2
  exit 1
fi
