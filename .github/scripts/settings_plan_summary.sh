#!/usr/bin/env bash
# Summarize a saved GitHub settings plan (terraform show -json output) for the approval Job Summary.
#
# Usage: settings_plan_summary.sh PLAN_JSON
# Prints markdown to stdout:
#   1. counts per kind: import, create, update, delete, replace, no-op
#   2. one row per changed resource (address, kind, actions). no-op resources are counted, not listed.
#   3. protected resources (repository ruleset, branch protection, default branch, repository environment and its
#      deployment policy): the NAMES of changed attributes, each with a direction hint (number or list up or down,
#      enforcement changed). Hints are words only. Values are never printed.
# Never prints attribute values, before/after data, or tfvars. Fail-closed: invalid JSON makes jq exit non-zero,
# and the caller stops. The caller must send stderr to a private file, because jq errors can echo input text.
set -euo pipefail

plan_json=${1:?usage: settings_plan_summary.sh PLAN_JSON}

# Fail closed before any summary is printed. Each case has its own exit code and message, so a broken input
# can never look like a real no-op. Exit 2: empty input. Exit 3: not a Terraform plan JSON (bad structure).
# Exit 4: a resource action this summary does not know (for example "forget").
if [[ ! -s "$plan_json" ]] || [[ -z "$(tr -d '[:space:]' < "$plan_json")" ]]; then
  echo 'settings_plan_summary: empty input (no plan JSON).' >&2
  exit 2
fi
if ! jq -e '
  type == "object"
  and ((.format_version // "") | type == "string" and startswith("1."))
  and ((.planned_values // null) | type == "object")
  and (if has("resource_changes") then (.resource_changes | type) == "array" else true end)
  and ([(.resource_changes // [])[] | ((.address | type) == "string") and ((.change.actions | type) == "array")] | all)
' "$plan_json" >/dev/null 2>&1; then
  echo 'settings_plan_summary: bad structure (not a Terraform plan JSON with format 1.x).' >&2
  exit 3
fi
# Exact match on the whole actions array. A joined string would let ["create,delete"] (one element) pass as a replace.
unsupported=$(jq -r '
  def supported: [["no-op"], ["read"], ["create"], ["update"], ["delete"], ["create", "delete"], ["delete", "create"]];
  [(.resource_changes // [])[] | .change.actions as $a | select(supported | any(. == $a) | not)]
  | length
' "$plan_json")
if [[ "$unsupported" != 0 ]]; then
  echo 'settings_plan_summary: unsupported action in the plan (not create, update, delete, replace, no-op, or read).' >&2
  exit 4
fi

jq -r '
  def protected:
    ((.type // "") | test("^github_(repository_ruleset|branch_protection(_v3)?|branch_default|repository_environment(_deployment_policy)?)$"));
  # import 표시 리소스는 가져온 뒤 바뀌는 값까지 같이 센다(RPL-541). 가져오기만(no-op)이면 "import", 바뀌면 "import+update"처럼 구분한다.
  # 예전에는 import가 우선이라 제자리 변경(update)이 import 행에 가려졌다.
  def kind:
    if .change.importing != null and .change.actions == ["no-op"] then "import"
    elif .change.importing != null then "import+" + (.change.actions | join("+"))
    elif .change.actions == ["create"] then "create"
    elif .change.actions == ["update"] then "update"
    elif .change.actions == ["delete"] then "delete"
    elif (.change.actions == ["create", "delete"] or .change.actions == ["delete", "create"]) then "replace"
    elif .change.actions == ["no-op"] then "no-op"
    else "other" end;
  def hint($k; $bv; $av):
    if ($bv | type) == "number" and ($av | type) == "number" then (if $av > $bv then "수치 증가" else "수치 감소" end)
    elif ($bv | type) == "array" and ($av | type) == "array" then
      (if ($av | length) > ($bv | length) then "목록 항목 증가"
       elif ($av | length) < ($bv | length) then "목록 항목 감소"
       else "목록 내용 변경" end)
    elif $k == "enforcement" then "enforcement 변경, 강화·완화 검토"
    else "값 변경, 방향 판단 필요" end;
  def attrs:
    (.change.before // {}) as $b
    | (.change.after // {}) as $a
    | [ (($b | keys) + ($a | keys)) | unique[] as $k
        | select(($b[$k]) != ($a[$k]))
        | "\($k) (\(hint($k; $b[$k]; $a[$k])))" ];
  [(.resource_changes // [])[] | select(.change.actions != ["read"])] as $rc
  | ["import", "import+create", "import+update", "import+create+delete", "import+delete+create", "create", "update", "delete", "replace", "no-op", "other"] as $kinds
  | "### 구분별 리소스 수",
    "| 구분 | 리소스 수 |", "|---|---|",
    ($kinds[] as $k | "| \($k) | \([$rc[] | select(kind == $k)] | length) |"),
    "",
    "### 변경 주소 (no-op 제외, 값 없음)",
    "| 주소 | 구분 | 행위 |", "|---|---|---|",
    ($rc[] | select(kind != "no-op")
      | "| `\(.address)` | \(kind) | \(.change.actions | join(" -> ")) |"),
    "",
    "### 보호 관련 리소스 (속성 이름과 방향 힌트만. 값은 출력하지 않는다)",
    "| 주소 | 구분 | 변경 속성 (방향 힌트) |", "|---|---|---|",
    ($rc[] | select(protected and kind != "no-op")
      | "| `\(.address)` | \(kind) | \(attrs | if length == 0 then "(속성 변경 없음)" else join(", ") end) |")
' "$plan_json"
