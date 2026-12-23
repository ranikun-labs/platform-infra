#!/usr/bin/env bash
# Shared helpers for the DEV Lambda release (RPL-647). Sourced by gate.sh, release.sh and rollback.sh; never run directly.
#
# Default off: validate_gate makes no AWS call. release.sh and rollback.sh stop with exit 0 before any AWS call
# unless LAMBDA_RELEASE_ENABLED is exactly "true".
# Output rule: print state labels and version numbers only. Never print AWS response bodies, secret values or account data.
# Retry rule: a write whose result is unknown is never retried. The code re-reads state once and stops.

LAMBDA_RELEASE_ALIAS="live"
LAMBDA_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAMBDA_RELEASE_KEY_PREFIX="dev-lambda"

die() {
  echo "FAIL: $*" >&2
  exit 1
}

info() {
  echo "$*"
}

# Fixed allowlist: product -> function name and the only caller repository allowed for it. Anything else is refused.
resolve_product() {
  case "${1:-}" in
    finance)
      FUNCTION_NAME="ranikun-finance-dev-lambda"
      ALLOWED_REPO="ranikun-labs/finance-harness-be"
      ;;
    carelog)
      FUNCTION_NAME="ranikun-carelog-dev-lambda"
      ALLOWED_REPO="ranikun-labs/carelog-be"
      ;;
    *)
      die "product is not on the allowlist (finance, carelog)"
      ;;
  esac
}

# Static checks only (no AWS). Sets GATE_ENABLED to true or false.
validate_gate() {
  resolve_product "${PRODUCT:-}"
  [[ "${CALLER_REPOSITORY:-}" == "$ALLOWED_REPO" ]] || die "caller repository is not allowed for this product"
  # Deploy ref and event: the product repositories deploy from a push to dev only (dev-release.yml in each repo).
  [[ "${CALLER_REF:-}" == "refs/heads/dev" ]] || die "caller ref must be refs/heads/dev"
  [[ "${EVENT_NAME:-}" == "push" ]] || die "caller event must be push"
  # The checked-out scripts must be the commit of the reusable workflow that is running (no caller-chosen old scripts).
  # job.workflow_repository is the repository that defines the running reusable workflow. Empty or other is refused.
  [[ "${WORKFLOW_REPOSITORY:-}" == "ranikun-labs/platform-infra" ]] \
    || die "workflow repository must be ranikun-labs/platform-infra"
  [[ "${WORKFLOW_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || die "workflow SHA is missing or invalid"
  [[ "$(git -C "$LAMBDA_ROOT" rev-parse HEAD 2>/dev/null || true)" == "$WORKFLOW_SHA" ]] \
    || die "checked-out scripts are not the reusable workflow commit"
  case "${MODE:-}" in
    release)
      [[ "${TEST_SHA:-}" =~ ^[0-9a-f]{40}$ && "${TEST_SHA:-}" == "${CALLER_SHA:-}" ]] \
        || die "test_sha must equal the caller's full commit SHA"
      ;;
    rollback)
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

# Reads the live alias into ALIAS_VERSION and ALIAS_REV. Returns 1 on failure, makes no change.
alias_read() {
  local out
  if ! out="$(aws lambda get-alias --function-name "$FUNCTION_NAME" --name "$LAMBDA_RELEASE_ALIAS" \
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

# Checks that the live alias points at the expected version and that its code is the expected digest and Active.
verify_live() {
  local expect_version="$1" expect_b64="$2" state code
  alias_read || return 1
  [[ "$ALIAS_VERSION" == "$expect_version" ]] || return 1
  if ! read -r state code <<<"$(fn_config "$LAMBDA_RELEASE_ALIAS" '[State,CodeSha256]')"; then
    return 1
  fi
  [[ "$state" == "Active" && "$code" == "$expect_b64" ]]
}

# rollback_to target [only_if_at]: moves the alias to target.
# only_if_at (optional): the version this run published. The alias is written only while it still points there.
# Writes use the RevisionId read immediately before, so a change between read and write is refused by AWS.
# Return codes: 0 = alias verified at target and Active. 3 = alias is elsewhere, not touched (manual check).
# 2 = rollback failed (manual action). After a failed write the alias is re-read once: at target and Active = success.
rollback_to() {
  local target="$1" only_if_at="${2:-}" state
  if ! alias_read; then
    echo "ROLLBACK FAILED: could not read alias $LAMBDA_RELEASE_ALIAS. Manual action required (not retried)." >&2
    return 2
  fi
  if [[ -n "$only_if_at" && "$ALIAS_VERSION" != "$only_if_at" ]]; then
    echo "Manual check required: alias $LAMBDA_RELEASE_ALIAS is at $ALIAS_VERSION, not at $only_if_at published by this run. Not touched." >&2
    return 3
  fi
  if ! aws lambda update-alias --function-name "$FUNCTION_NAME" --name "$LAMBDA_RELEASE_ALIAS" \
      --function-version "$target" --revision-id "$ALIAS_REV" --output json >/dev/null 2>&1; then
    if alias_read && [[ "$ALIAS_VERSION" == "$target" ]]; then
      state="$(fn_config "$LAMBDA_RELEASE_ALIAS" State 2>/dev/null || true)"
      if [[ "$state" == "Active" ]]; then
        info "revert write reported an error, but the alias is at $target and Active; treated as success"
        return 0
      fi
    fi
    echo "ROLLBACK FAILED: update-alias to $target failed; alias $LAMBDA_RELEASE_ALIAS is at ${ALIAS_VERSION:-unknown}. Manual action required (not retried)." >&2
    return 2
  fi
  if alias_read && [[ "$ALIAS_VERSION" == "$target" ]]; then
    state="$(fn_config "$LAMBDA_RELEASE_ALIAS" State 2>/dev/null || true)"
    [[ "$state" == "Active" ]] && return 0
  fi
  echo "ROLLBACK FAILED: alias $LAMBDA_RELEASE_ALIAS is at ${ALIAS_VERSION:-unknown} after rollback to $target. Manual action required." >&2
  return 2
}
