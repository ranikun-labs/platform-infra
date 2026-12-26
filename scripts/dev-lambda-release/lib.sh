#!/usr/bin/env bash
# Shared helpers for the DEV Lambda release (RPL-647). Sourced by gate.sh, release.sh and rollback.sh; never run directly.
#
# Default off: validate_gate makes no AWS call. release.sh and rollback.sh stop with exit 0 before any AWS call
# unless LAMBDA_RELEASE_ENABLED is exactly "true".
# Output rule: print state labels and version numbers only. Never print AWS response bodies, secret values or account data.
# Retry rule: a write whose result is unknown is never retried. The code re-reads state once and stops.

LAMBDA_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAMBDA_RELEASE_KEY_PREFIX="dev-lambda"

die() {
  echo "FAIL: $*" >&2
  exit 1
}

info() {
  echo "$*"
}

# Fixed allowlist: product -> function name, the only caller repository allowed for it, the aliases a release moves
# (in move order) and whether the product has a database. Anything else is refused.
# finance and carelog keep the single alias `live`. document-hub (RPL-633) has no database and moves `web` then `mcp`.
resolve_product() {
  case "${1:-}" in
    finance)
      FUNCTION_NAME="ranikun-finance-dev-lambda"
      ALLOWED_REPO="ranikun-labs/finance-harness-be"
      RELEASE_ALIASES="live"
      PRODUCT_HAS_DB="yes"
      ;;
    carelog)
      FUNCTION_NAME="ranikun-carelog-dev-lambda"
      ALLOWED_REPO="ranikun-labs/carelog-be"
      RELEASE_ALIASES="live"
      PRODUCT_HAS_DB="yes"
      ;;
    document-hub)
      FUNCTION_NAME="dev-platform-document-hub"
      ALLOWED_REPO="ranikun-labs/platform-services"
      RELEASE_ALIASES="web mcp"
      # No database: the DB migration gate is declared off for this product (see db_gate), not switched off by an empty input.
      PRODUCT_HAS_DB="no"
      ;;
    *)
      die "product is not on the allowlist (finance, carelog, document-hub)"
      ;;
  esac
}

# Message wording: one alias reads "alias live", several read "aliases web, mcp". pick returns the singular or plural text.
is_multi_alias() {
  [[ "$RELEASE_ALIASES" == *" "* ]]
}

alias_subject() {
  if is_multi_alias; then
    echo "aliases ${RELEASE_ALIASES// /, }"
  else
    echo "alias $RELEASE_ALIASES"
  fi
}

pick() {
  if is_multi_alias; then echo "$2"; else echo "$1"; fi
}

# Prefix for messages that do not name the alias when there is only one: "" or "web ".
alias_tag() {
  if is_multi_alias; then echo "$1 "; fi
}

# Static checks only (no AWS). Sets GATE_ENABLED to true or false.
validate_gate() {
  resolve_product "${PRODUCT:-}"
  [[ "${CALLER_REPOSITORY:-}" == "$ALLOWED_REPO" ]] || die "caller repository is not allowed for this product"
  # Deploy ref and event: the product repositories deploy from a push to dev only (dev-release.yml in each repo).
  [[ "${CALLER_REF:-}" == "refs/heads/dev" ]] || die "caller ref must be refs/heads/dev"
  # The checked-out scripts must be the commit of the reusable workflow that is running (no caller-chosen old scripts).
  # job.workflow_repository is the repository that defines the running reusable workflow. Empty or other is refused.
  [[ "${WORKFLOW_REPOSITORY:-}" == "ranikun-labs/platform-infra" ]] \
    || die "workflow repository must be ranikun-labs/platform-infra"
  [[ "${WORKFLOW_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || die "workflow SHA is missing or invalid"
  [[ "$(git -C "$LAMBDA_ROOT" rev-parse HEAD 2>/dev/null || true)" == "$WORKFLOW_SHA" ]] \
    || die "checked-out scripts are not the reusable workflow commit"
  case "${MODE:-}" in
    release)
      [[ "${EVENT_NAME:-}" == "push" ]] || die "release runs only from a push to dev (rollback alone may use workflow_dispatch)"
      [[ "${TEST_SHA:-}" =~ ^[0-9a-f]{40}$ && "${TEST_SHA:-}" == "${CALLER_SHA:-}" ]] \
        || die "test_sha must equal the caller's full commit SHA"
      ;;
    rollback)
      [[ "${EVENT_NAME:-}" == "push" || "${EVENT_NAME:-}" == "workflow_dispatch" ]] \
        || die "rollback runs only from a push or a manual workflow_dispatch to dev"
      ;;
    *)
      die "mode must be release or rollback"
      ;;
  esac
  if [[ "${LAMBDA_RELEASE_ENABLED:-}" == "true" ]]; then
    GATE_ENABLED=true
  else
    GATE_ENABLED=false
  fi
}

# Stale-commit guard (same rule as dev-ecs-release.yml): a newer push to dev deploys on its own run, so this run must not
# write. Returns 0 when TEST_SHA is still the dev tip, 10 when superseded (SUPERSEDED_BY set). A failed read dies (fail closed).
check_dev_tip() {
  local tip
  tip="$(gh api "repos/${CALLER_REPOSITORY}/git/ref/heads/dev" --jq '.object.sha' 2>/dev/null)" \
    || die "unable to read the current tip of dev (nothing deployed; fail closed)"
  [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || die "invalid tip response for dev (nothing deployed)"
  if [[ "$tip" != "$TEST_SHA" ]]; then
    SUPERSEDED_BY="$tip"
    return 10
  fi
  return 0
}

# DB migration guard (same rule as dev-ecs-release.yml). Diff base is the operator-confirmed applied SHA, not the previous push.
# Returns 0 when no migration path changed, 10 when blocked (unknown base or a migration changed), dies on invalid input.
# Input: MIGRATION_PATH_REGEX (empty = gate off), DB_APPLIED_SHA or DB_APPLIED_SHA_SSM_PARAMETER (SSM wins), REPO_DIR (caller checkout, full history).
db_gate() {
  local applied="${DB_APPLIED_SHA:-}" zero=0000000000000000000000000000000000000000 changed rc=0
  # A product with no database (document-hub) is declared in resolve_product, so the gate is not applicable by design.
  # An empty input never decides this alone: any migration input for such a product is refused, and no check is claimed.
  if [[ "${PRODUCT_HAS_DB:-yes}" == "no" ]]; then
    [[ -z "${MIGRATION_PATH_REGEX:-}" && -z "$applied" && -z "${DB_APPLIED_SHA_SSM_PARAMETER:-}" ]] \
      || die "$PRODUCT has no database: migration inputs must be empty (fail closed)"
    echo "DB migration gate: not applicable, $PRODUCT has no database (declared in lib.sh)"
    return 0
  fi
  if [[ -z "${MIGRATION_PATH_REGEX:-}" ]]; then
    echo "::warning title=DB migration gate is off::MIGRATION_PATH_REGEX is empty; migration paths are NOT checked for this product"
    return 0
  fi
  if [[ -n "${DB_APPLIED_SHA_SSM_PARAMETER:-}" ]]; then
    [[ "$DB_APPLIED_SHA_SSM_PARAMETER" =~ ^/[A-Za-z0-9_./-]+$ ]] || die "db_applied_sha_ssm_parameter has an invalid format"
    applied="$(aws ssm get-parameter --name "$DB_APPLIED_SHA_SSM_PARAMETER" --query 'Parameter.Value' --output text 2>/dev/null)" \
      || die "unable to read the applied DB SHA from SSM (fail closed)"
    [[ "$applied" =~ ^[0-9a-f]{40}$ && "$applied" != "$zero" ]] \
      || die "the applied DB SHA in SSM is a placeholder, empty, all-zero or not a full SHA (fail closed)"
  fi
  if [[ ! "$applied" =~ ^[0-9a-f]{40}$ || "$applied" == "$zero" ]] \
      || ! git -C "$REPO_DIR" merge-base --is-ancestor "$applied" "$TEST_SHA" 2>/dev/null; then
    echo "DB migration gate: applied SHA is empty, all-zero, unreachable or not an ancestor of test_sha; cannot prove no migration is unapplied (blocked)"
    return 10
  fi
  changed="$(git -C "$REPO_DIR" diff --name-only --no-renames "$applied" "$TEST_SHA")" || die "git diff failed (fail closed)"
  grep -E -- "$MIGRATION_PATH_REGEX" >/dev/null <<<"$changed" || rc=$?
  (( rc <= 1 )) || die "migration_path_regex is not a valid extended regular expression"
  if (( rc == 0 )); then
    echo "DB migration gate: a migration path changed since the applied SHA; run the migration first (blocked)"
    return 10
  fi
  return 0
}

# Deployment state for the workflow output (never "deployed" unless the alias really moved or the version is already live).
record_state() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "deploy_state=$1" >>"$GITHUB_OUTPUT"
  fi
  case "$1" in
    deployed|already_deployed|rolled_back|already_at_target) info "deploy_state=$1" ;;
    *) echo "::notice title=Deploy not performed::deploy_state=$1; nothing was deployed by this run" ;;
  esac
}

is_published_version() {
  [[ "${1:-}" =~ ^[1-9][0-9]{0,9}$ ]]
}

# Lambda CodeSha256 is base64 of the raw 32-byte digest. Input is validated as 64 lowercase hex first.
hex_to_b64() {
  [[ "${1:-}" =~ ^[0-9a-f]{64}$ ]] || die "internal: not a SHA-256 hex digest"
  printf "$(printf '%s' "$1" | sed 's/../\\x&/g')" | base64 -w0
}

make_work_dir() {
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
}

# Local checks before any AWS call: digest, zip structure, uncompressed size cap (default 250 MiB).
verify_zip() {
  local path="$1" expected="$2" actual unzipped limit
  actual="$(sha256sum "$path" | cut -d' ' -f1)"
  [[ "$actual" == "$expected" ]] || die "SHA-256 mismatch: the zip does not match the expected digest (nothing uploaded)"
  unzip -tqq "$path" >/dev/null 2>&1 || die "file is not a valid zip (nothing uploaded)"
  unzipped="$(unzip -l "$path" | awk 'END{print $1}')"
  [[ "$unzipped" =~ ^[0-9]+$ ]] || die "could not read the uncompressed size (nothing uploaded)"
  limit="${LAMBDA_RELEASE_MAX_UNZIPPED_BYTES:-262144000}"
  (( unzipped <= limit )) || die "uncompressed size exceeds the limit of 250 MiB (nothing uploaded)"
  info "zip check ok: SHA-256 matches, uncompressed $unzipped bytes"
}

# Reads one alias (argument) into ALIAS_VERSION and ALIAS_REV. Returns 1 on failure, makes no change.
alias_read() {
  local name="$1" out
  if ! out="$(aws lambda get-alias --function-name "$FUNCTION_NAME" --name "$name" \
      --query '[FunctionVersion,RevisionId]' --output text)"; then
    return 1
  fi
  read -r ALIAS_VERSION ALIAS_REV <<<"$out"
  [[ -n "${ALIAS_VERSION:-}" && -n "${ALIAS_REV:-}" ]]
}

# fn_config [qualifier] query: read one or more fields of the function configuration.
fn_config() {
  local qualifier="${1:-}" query="$2"
  local -a q=()
  if [[ -n "$qualifier" ]]; then
    q=(--qualifier "$qualifier")
  fi
  aws lambda get-function-configuration --function-name "$FUNCTION_NAME" ${q[@]+"${q[@]}"} \
    --query "$query" --output text
}

# Checks that one alias points at the expected version and that its code is the expected digest and Active.
verify_live() {
  local name="$1" expect_version="$2" expect_b64="$3" state code
  alias_read "$name" || return 1
  [[ "$ALIAS_VERSION" == "$expect_version" ]] || return 1
  if ! read -r state code <<<"$(fn_config "$name" '[State,CodeSha256]')"; then
    return 1
  fi
  [[ "$state" == "Active" && "$code" == "$expect_b64" ]]
}

# rollback_to alias target [only_if_at]: moves one alias to target.
# only_if_at (optional): the version this run published. The alias is written only while it still points there.
# Writes use the RevisionId read immediately before, so a change between read and write is refused by AWS.
# Return codes: 0 = alias verified at target and Active. 3 = alias is elsewhere, not touched (manual check).
# 2 = rollback failed (manual action). After a failed write the alias is re-read once: at target and Active = success.
rollback_to() {
  local name="$1" target="$2" only_if_at="${3:-}" state
  if ! alias_read "$name"; then
    echo "ROLLBACK FAILED: could not read alias $name. Manual action required (not retried)." >&2
    return 2
  fi
  # Undo only: the alias already serves the target (the previous version), so nothing is written. Verified, not assumed.
  if [[ -n "$only_if_at" && "$ALIAS_VERSION" == "$target" ]]; then
    state="$(fn_config "$name" State 2>/dev/null || true)"
    [[ "$state" == "Active" ]] && return 0
    echo "ROLLBACK FAILED: alias $name already points at $target but its state is not Active. Manual action required." >&2
    return 2
  fi
  if [[ -n "$only_if_at" && "$ALIAS_VERSION" != "$only_if_at" ]]; then
    echo "Manual check required: alias $name is at $ALIAS_VERSION, not at $only_if_at published by this run. Not touched." >&2
    return 3
  fi
  if ! aws lambda update-alias --function-name "$FUNCTION_NAME" --name "$name" \
      --function-version "$target" --revision-id "$ALIAS_REV" --output json >/dev/null 2>&1; then
    if alias_read "$name" && [[ "$ALIAS_VERSION" == "$target" ]]; then
      state="$(fn_config "$name" State 2>/dev/null || true)"
      if [[ "$state" == "Active" ]]; then
        info "revert write reported an error, but the alias is at $target and Active; treated as success"
        return 0
      fi
    fi
    echo "ROLLBACK FAILED: update-alias to $target failed; alias $name is at ${ALIAS_VERSION:-unknown}. Manual action required (not retried)." >&2
    return 2
  fi
  if alias_read "$name" && [[ "$ALIAS_VERSION" == "$target" ]]; then
    state="$(fn_config "$name" State 2>/dev/null || true)"
    [[ "$state" == "Active" ]] && return 0
  fi
  echo "ROLLBACK FAILED: alias $name is at ${ALIAS_VERSION:-unknown} after rollback to $target. Manual action required." >&2
  return 2
}

# Puts back every alias a write was issued for (array ATTEMPTED, newest first). This includes an alias whose write result
# is unknown, because its state may have changed although the call reported an error. rollback_to writes only while the
# alias is at new (this run's version); at prev it is verified and left alone; anything else is not touched.
# Then every release alias is read back. Return 0 only when all read back at prev. 3 = an alias is at another version
# (not touched), 2 = a revert or a read failed. The caller reports 0 as reverted and anything else as not reverted.
undo_attempted() {
  local prev="$1" new="$2" i a r rc=0
  for (( i=${#ATTEMPTED[@]}-1; i>=0; i-- )); do
    a="${ATTEMPTED[i]}"
    r=0
    rollback_to "$a" "$prev" "$new" || r=$?
    if (( r == 2 )); then
      rc=2
    elif (( r == 3 && rc != 2 )); then
      rc=3
    fi
  done
  for a in $RELEASE_ALIASES; do
    if ! alias_read "$a"; then
      rc=2
    elif [[ "$ALIAS_VERSION" != "$prev" ]] && (( rc != 2 )); then
      rc=3
    fi
  done
  return $rc
}

# Multi-alias only: one line per alias with its current version, so a partial failure names the version each alias is on.
print_alias_states() {
  is_multi_alias || return 0
  local a
  for a in $RELEASE_ALIASES; do
    if alias_read "$a"; then
      echo "alias $a is at $ALIAS_VERSION" >&2
    else
      echo "alias $a: version unknown (read failed)" >&2
    fi
  done
}
