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

# Product list (RPL-647 A): config/dev-lambda-products.json in the pinned workflow commit (LAMBDA_ROOT). Read with jq.
# Only this fixed relative path is read. Environment variables and the calling repository cannot change it.
# Any problem stops before AWS: no jq, no file, broken JSON, unknown product, empty value, duplicate function name.
PRODUCT_CONFIG_FILE="$LAMBDA_ROOT/config/dev-lambda-products.json"

product_config_check() {
  command -v jq >/dev/null 2>&1 || die "jq is missing on this runner; refused before AWS"
  [[ -f "$PRODUCT_CONFIG_FILE" ]] || die "product list file is missing; refused before AWS"
  jq -e '.products | type == "object" and length > 0' "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 \
    || die "product list file is broken; refused before AWS"
  # Two products must never name the same function (a release would move another product's alias).
  jq -e '([.products[].function_name] | length) == ([.products[].function_name] | unique | length)' "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 \
    || die "product list names one function for two products; refused before AWS"
}

resolve_product() {
  product_config_check
  local p="${1:-}"
  [[ -n "$p" ]] || die "product is not on the allowlist (empty product); refused before AWS"
  jq -e --arg p "$p" '.products | has($p)' "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 \
    || die "product is not on the allowlist (not in the product list); refused before AWS"
  FUNCTION_NAME="$(jq -r --arg p "$p" '.products[$p].function_name // ""' "$PRODUCT_CONFIG_FILE")"
  ALLOWED_REPO="$(jq -r --arg p "$p" '.products[$p].repository // ""' "$PRODUCT_CONFIG_FILE")"
  RELEASE_ALIASES="$(jq -r --arg p "$p" '(.products[$p].aliases // []) | join(" ")' "$PRODUCT_CONFIG_FILE")"
  [[ "$FUNCTION_NAME" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || die "product list: function name is empty or invalid; refused before AWS"
  [[ "$ALLOWED_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "product list: repository is empty or invalid; refused before AWS"
  [[ -n "$RELEASE_ALIASES" ]] || die "product list: no alias to move; refused before AWS"
  # Type and shape checks (RPL-647 review). Error text names only the product and the item, never a value.
  local key
  for key in requires_db_check route_required writes_manifest; do
    jq -e --arg p "$p" --arg k "$key" '.products[$p] | has($k) and (.[$k] | type == "boolean")' "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 \
      || die "product list: $p.$key must be true or false (JSON boolean); refused before AWS"
  done
  jq -e --arg p "$p" '.products[$p].route_required == false or ((.products[$p].public_host | type) == "string" and (.products[$p].public_host | length) > 0)' \
    "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 \
    || die "product list: $p.public_host is required when route_required is true; refused before AWS"
  jq -e --arg p "$p" '(.products[$p].aliases | type == "array") and all(.products[$p].aliases[]; type == "string")' \
    "$PRODUCT_CONFIG_FILE" >/dev/null 2>&1 || die "product list: $p.aliases must be a list of names; refused before AWS"
  while IFS= read -r alias_name; do
    [[ "$alias_name" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || die "product list: $p has an alias name with an invalid format; refused before AWS"
  done < <(jq -r --arg p "$p" '.products[$p].aliases[]' "$PRODUCT_CONFIG_FILE")
  # Caller files must sit under this product's own repository (.github/workflows/).
  while IFS= read -r caller_file; do
    [[ "$caller_file" == "$ALLOWED_REPO/.github/workflows/"* ]] || die "product list: $p has a caller file outside its repository; refused before AWS"
  done < <(jq -r --arg p "$p" '((.products[$p].caller_workflows.release // []) + (.products[$p].caller_workflows.rollback // []))[]' "$PRODUCT_CONFIG_FILE")
  # DB migration gate: declared per product (no database = off), never by an empty input.
  PRODUCT_HAS_DB="$(jq -r --arg p "$p" 'if .products[$p].requires_db_check then "yes" else "no" end' "$PRODUCT_CONFIG_FILE")"
  # Route check: the API must be verified to point at alias live before any write (identity, OAuth, MCP).
  ROUTE_REQUIRED="$(jq -r --arg p "$p" 'if .products[$p].route_required then "yes" else "no" end' "$PRODUCT_CONFIG_FILE")"
  # Public domain whose API mapping must call the release alias. Fixed in the list; not a caller input.
  ROUTE_DOMAIN="$(jq -r --arg p "$p" '.products[$p].public_host // ""' "$PRODUCT_CONFIG_FILE")"
  # OAuth and MCP packages come from oh-my-ai scripts/deploy/build-lambda-zip.sh. Its output is required (verify_manifest).
  BUILDER_MANIFEST="$(jq -r --arg p "$p" 'if .products[$p].writes_manifest then "yes" else "no" end' "$PRODUCT_CONFIG_FILE")"
  # Caller workflow files (path without @ref) allowed for this product. Empty = refused (no caller yet).
  # A file that picks the product from its own input (rollback) cannot separate products; see docs 12.12.
  CALLER_WORKFLOWS="$(jq -r --arg p "$p" '((.products[$p].caller_workflows.release // []) + (.products[$p].caller_workflows.rollback // [])) | join(" ")' "$PRODUCT_CONFIG_FILE")"
  # New products (2026-12-28 review M3): migration regex and db_or_format_change must be given explicitly.
  NEW_PRODUCT="no"
  if [[ "${ROUTE_REQUIRED:-no}" == "yes" ]]; then NEW_PRODUCT="yes"; fi
  # Read-only public checks after the switch. Format per entry:
  #   METHOD|URL|expected HTTP code|body regex (empty = not checked)|Origin header (empty = none)|JSON body (empty = none)
  #   |fake bearer token (optional; a made-up text, never a real token)
  # Only addresses found in the code (docs/dev-lambda-release.md 12절). Only a transient result is retried, at most 2 times.
  PUBLIC_CHECKS=()
  case "${1:-}" in
    devai-oauth)
      # server/oauth/lambda-entry.mjs: oidc-provider serves AS metadata at this path.
      # server/oauth/disconnect-flow.mjs:50-57 (oh-my-ai dev e37e7001): a start without parameters is refused with 400 before
      # the store is touched. NEVER add clientId or disconnectKey here: a valid request writes a record. 503 = the feature is
      # off or not configured (lambda-entry.mjs:206), which is a failed check. No Origin header: any Origin gets 403.
      PUBLIC_CHECKS=(
        'GET|https://oauth.devai.ranikunlabs.com/.well-known/oauth-authorization-server|200|"issuer"||'
        'GET|https://oauth.devai.ranikunlabs.com/disconnect/start|400|"error":"invalid_request"||'
      )
      ;;
    devai-mcp)
      # oh-my-ai server/src/lambda.mjs:100-124 (dev e37e7001): no token = 401 without a store read; an unknown access token =
      # 401 after one read of the token table (oauth/verify-access.mjs:45-49), 503 when the store cannot be read. Nothing is
      # written: the failure counter is instance memory. -32001 is the app's own error code, so a 401 made by API Gateway fails.
      PUBLIC_CHECKS=(
        'POST|https://mcp.devai.ranikunlabs.com/mcp|401|"code":-32001||{"jsonrpc":"2.0","id":1,"method":"ping"}'
        'POST|https://mcp.devai.ranikunlabs.com/mcp|401|"code":-32001||{"jsonrpc":"2.0","id":1,"method":"ping"}|fake-token-for-release-check'
      )
      ;;
    identity)
      # Without a token this route answers 401 {"error":"UNAUTHENTICATED"} before the controller runs (platform-services
      # DevAiConsentBearerFilter.java:107). The only write is the IP rate-limit counter (DynamoDevAiIpRateLimiter.java:66).
      # The old code answers the same: it does NOT prove that a login succeeds or that the answer comes from the new code.
      PUBLIC_CHECKS=('POST|https://api.devai.ranikunlabs.com/api/v1/auth/dev-ai/consent/token|401|"error":"UNAUTHENTICATED"|https://devai.ranikunlabs.com|{}')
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
# RPL-647 C안: the calling workflow file must be one of this product's allowed files, on dev. github.workflow_ref is the
# caller's file inside a reusable workflow (GitHub: "the github context is always associated with the caller workflow").
# This stops a mistaken call from another file. It does NOT stop someone who can merge to dev from changing the allowed file.
check_caller_workflow() {
  [[ -n "${CALLER_WORKFLOWS:-}" ]] || die "this product has no caller workflow yet; refused (nothing deployed)"
  [[ -n "${CALLER_WORKFLOW_REF:-}" ]] || die "caller workflow ref (github.workflow_ref) is missing; refused before AWS"
  local w
  for w in $CALLER_WORKFLOWS; do
    [[ "$CALLER_WORKFLOW_REF" == "$w@refs/heads/dev" ]] && return 0
  done
  die "caller workflow is not allowed for this product (expected <allowed file>@refs/heads/dev)"
}

validate_gate() {
  resolve_product "${PRODUCT:-}"
  [[ "${CALLER_REPOSITORY:-}" == "$ALLOWED_REPO" ]] || die "caller repository is not allowed for this product"
  check_caller_workflow
  # The DEV account ID comes from a repository variable; a wrong value would only show later, so refuse it here.
  [[ "${DEV_AWS_ACCOUNT_ID:-}" =~ ^[0-9]{12}$ ]] || die "DEV_AWS_ACCOUNT_ID is missing or not 12 digits; refused before AWS"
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
    # Skip (superseded) only when the newer commit descends from the tested one. Anything else is a failure.
    local status
    status="$(gh api "repos/${CALLER_REPOSITORY}/compare/${TEST_SHA}...${tip}" --jq '.status' 2>/dev/null)" \
      || die "unable to compare dev with test_sha (nothing deployed; fail closed)"
    [[ "$status" == "ahead" ]] \
      || die "dev moved to a commit that does not descend from test_sha (status $status); this is a failure, not a skip (nothing deployed)"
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

# Deployment state for the workflow output. deployed and already_deployed are the only successful release states.
record_state() {
  STATE_RECORDED=1
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "deploy_state=$1" >>"$GITHUB_OUTPUT"
  fi
  case "$1" in
    deployed|already_deployed|rolled_back|already_at_target) info "deploy_state=$1" ;;
    deployed_unverified)
      echo "::error title=Deploy not verified::deploy_state=$1; the version is live but no public check confirmed it" ;;
    failed_manual_required)
      echo "::error title=Manual check required::deploy_state=$1; a write was started, so check the function, the alias and the version" ;;
    *) echo "::notice title=Deploy not performed::deploy_state=$1; nothing was deployed by this run" ;;
  esac
}

# Exit handling (review m1). From the first write on, a run that ends without a recorded state (any die, a failed
# command, a cancelled job) records failed_manual_required. The exit code of the run is kept.
# The S3 upload is not such a write: the function and the alias are untouched. It only leaves the message below.
WRITE_STARTED=0
UPLOAD_STARTED=0
STATE_RECORDED=0
on_exit() {
  if [[ "$WRITE_STARTED" == "1" && "$STATE_RECORDED" != "1" ]]; then
    echo "FAIL: stopped after a write was started; a person must check the state (failed_manual_required)" >&2
    record_state failed_manual_required
  elif [[ "$UPLOAD_STARTED" == "1" && "$WRITE_STARTED" != "1" ]]; then
    echo "::notice title=Only the package was uploaded::the function and the alias were not changed by this run; the zip may remain in S3 at $KEY"
  fi
  if [[ -n "${WORK:-}" ]]; then rm -rf "$WORK"; fi
}

install_exit_handler() {
  trap on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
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
  # Removed by on_exit.
  WORK="$(mktemp -d)"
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

# verify_manifest PATH ZIP SHA256 COMMIT: the saved standard output of oh-my-ai scripts/deploy/build-lambda-zip.sh.
# The builder can leave a zip behind when a later check fails, so the zip alone proves nothing. It prints these four lines
# only after every check passed, as its last step: a complete manifest is the evidence of exit code 0.
verify_manifest() {
  local path="$1" zip="$2" sha="$3" commit="$4" stop="(nothing uploaded)" key
  [[ -n "$path" && -f "$path" && ! -L "$path" ]] \
    || die "$PRODUCT: the builder manifest is missing; the zip is not proven to have passed the builder's checks $stop"
  for key in head_sha package_zip package_sha256 package_bytes; do
    [[ "$(grep -c "^$key=" "$path")" == "1" ]] || die "builder manifest: $key must appear exactly once; the build did not finish $stop"
  done
  grep -qxF "head_sha=$commit" "$path" || die "builder manifest: head_sha is not test_sha $stop"
  grep -qxF "package_sha256=$sha" "$path" || die "builder manifest: package_sha256 is not the digest of this zip $stop"
  grep -qxF "package_bytes=$(stat -c %s "$zip")" "$path" || die "builder manifest: package_bytes is not the size of this zip $stop"
  info "builder manifest ok: source commit, digest and size match"
}

# Printed with every success, so a green run is not read as more than it is.
CHECK_LIMIT="These checks do not prove that a login succeeds or that a revoked token is refused."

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

# wait_version_active VERSION DEFAULT_LIMIT_SECONDS (RPL-647): called after publish-version and before any alias write,
# and before a rollback moves an alias to its target. A new version can start Pending (SnapStart optimization also runs
# after publish), so the alias must not point at it before it is Active. Passes only when State is Active and, when
# SnapStart is on (ApplyOn set and not None), OptimizationStatus is On. Failed, Inactive, an unknown or empty state, a
# read error, or the time budget returns 1 with WAIT_REASON. The budget is real elapsed time (bash SECONDS), limit
# LAMBDA_RELEASE_ACTIVE_TIMEOUT_SECONDS or the caller's default (release 600, rollback 300). A poll cap
# (LAMBDA_RELEASE_MAX_POLLS, default 120) also ends the loop, so a zero interval (tests) cannot spin forever.
# Poll interval LAMBDA_RELEASE_POLL_SECONDS (default 5). Only read-only calls: no alias or code is written here.
wait_version_active() {
  local version="$1" default_limit="$2"
  local limit="${LAMBDA_RELEASE_ACTIVE_TIMEOUT_SECONDS:-$default_limit}"
  local interval="${LAMBDA_RELEASE_POLL_SECONDS:-5}" max_polls="${LAMBDA_RELEASE_MAX_POLLS:-120}"
  local start=$SECONDS polls=0 out state apply opt
  WAIT_REASON=""
  while :; do
    polls=$(( polls + 1 ))
    if ! out="$(fn_config "$version" '[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]' 2>/dev/null)"; then
      WAIT_REASON="could not read version $version (read error)"
      return 1
    fi
    read -r state apply opt <<<"$out"
    case "$state" in
      Active)
        if [[ -z "${apply:-}" || "$apply" == "None" || "$opt" == "On" ]]; then
          return 0
        fi
        # SnapStart on: Active alone is not enough, the optimization must be On.
        ;;
      Pending)
        ;;
      Failed|Inactive)
        WAIT_REASON="version $version is $state"
        return 1
        ;;
      *)
        WAIT_REASON="version $version is in an unknown state (${state:-empty})"
        return 1
        ;;
    esac
    if (( SECONDS - start >= limit || polls >= max_polls )); then
      WAIT_REASON="timeout after $(( SECONDS - start ))s and $polls polls: version $version is ${state:-empty}${apply:+, SnapStart $apply/${opt:-none}}"
      return 1
    fi
    sleep "$interval"
  done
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

# ---- RPL-647 (2026-12-28): configuration fingerprint, route check, public checks, DB hold.

# Compared configuration fields (review m2): name=jq path. Every value is reduced to a hash that stays in a variable.
CONFIG_FIELDS=(
  'names=(.Environment.Variables // {}) | keys'
  'values=(.Environment.Variables // {})'
  'memory=.MemorySize'
  'timeout=.Timeout'
  'runtime=.Runtime'
  'handler=.Handler'
  'role=.Role'
  'arch=(.Architectures // []) | sort'
  'layers=(.Layers // []) | map(.Arn)'
  'vpc=[(.VpcConfig.SubnetIds // [] | sort), (.VpcConfig.SecurityGroupIds // [] | sort)]'
  'ephemeral=.EphemeralStorage.Size'
  'kms=.KMSKeyArn'
  'tracing=.TracingConfig.Mode'
  'deadletter=.DeadLetterConfig.TargetArn'
  'filesystems=(.FileSystemConfigs // []) | map([.Arn, .LocalMountPath])'
  'snapstart=.SnapStart.ApplyOn'
  'logging=.LoggingConfig'
)

# config_fp [qualifier]: prints name=hash for every compared field. Callers keep it in a variable and never print it.
config_fp() {
  local qualifier="${1:-}" json f hash out=""
  local -a q=()
  if [[ -n "$qualifier" ]]; then q=(--qualifier "$qualifier"); fi
  json="$(aws lambda get-function-configuration --function-name "$FUNCTION_NAME" ${q[@]+"${q[@]}"} --output json 2>/dev/null)" \
    || die "cannot read the configuration of ${qualifier:-\$LATEST}"
  # An empty or partial answer would make both sides look equal.
  jq -e '(.MemorySize | type) == "number"' <<<"$json" >/dev/null 2>&1 \
    || die "cannot parse the configuration of ${qualifier:-\$LATEST}"
  # An environment error (for example no KMS decrypt permission) hides the variables: both sides would look equal.
  jq -e '.Environment.Error == null' <<<"$json" >/dev/null 2>&1 \
    || die "the configuration of ${qualifier:-\$LATEST} reports an environment error; cannot compare"
  for f in "${CONFIG_FIELDS[@]}"; do
    hash="$(jq -cS "${f#*=}" <<<"$json" 2>/dev/null | sha256sum | cut -d' ' -f1)" \
      || die "cannot parse the configuration of ${qualifier:-\$LATEST}"
    out+="${f%%=*}=$hash "
  done
  echo "$out"
}

# config_same LABEL_A FP_A LABEL_B FP_B: 0 when equal. Prints only the field names that differ, never values.
config_same() {
  [[ "$2" == "$4" ]] && return 0
  local f
  for f in "${CONFIG_FIELDS[@]}"; do
    f="${f%%=*}"
    if [[ "$(tr ' ' '\n' <<<"$2" | grep "^$f=")" != "$(tr ' ' '\n' <<<"$4" | grep "^$f=")" ]]; then
      echo "configuration differs between $1 and $3 in: $f" >&2
    fi
  done
  return 1
}

# config_gate LABEL_A FP_A LABEL_B FP_B: like config_same, but release_confirm_config_diff=true lets a difference through
# (review m2). The differing field names were already printed by config_same. Values and hashes are never printed.
config_gate() {
  config_same "$@" && return 0
  if [[ "${RELEASE_CONFIRM_CONFIG_DIFF:-false}" == "true" ]]; then
    echo "configuration differs; continuing because release_confirm_config_diff=true was given" >&2
    return 0
  fi
  return 1
}

# api_items OPERATION [ARGS...]: every element of an apigatewayv2 list call, one JSON object per line, all pages.
# The AWS CLI does not page get-api-mappings by itself, so NextToken is followed here for every list call.
api_items() {
  local op="$1" page token="" seen=" " n=0
  shift
  local -a next=()
  while :; do
    page="$(aws apigatewayv2 "$op" "$@" ${next[@]+"${next[@]}"} --no-paginate --output json 2>/dev/null)" \
      || die "cannot read $op for $ROUTE_DOMAIN (fail closed; the function code was not updated)"
    jq -e '(.Items | type) == "array"' <<<"$page" >/dev/null 2>&1 \
      || die "unexpected answer from $op for $ROUTE_DOMAIN (fail closed; the function code was not updated)"
    jq -c '.Items[]' <<<"$page"
    token="$(jq -r '.NextToken // ""' <<<"$page")"
    if [[ -z "$token" ]]; then return 0; fi
    n=$((n + 1))
    if [[ "$seen" == *" $token "* ]] || (( n >= 100 )); then
      die "$op for $ROUTE_DOMAIN does not end (fail closed; the function code was not updated)"
    fi
    seen+="$token "
    next=(--next-token "$token")
  done
}

# route_check (review M1): read-only proof that the public domain reaches this function only through the release alias.
# Fixed domain -> its API mappings -> every route -> each integration. Every integration that names this function must be
# exactly this account, region, function and alias, and at least one must exist. Anything unreadable refuses.
# Another alias is refused too: Terraform has no such integration. Identity's alias document-hub is invoked by the
# document hub role directly (environments/dev/identity-lambda/main.tf), not through an API.
# Not covered: other domains, event sources, direct invokes, and a stage that serves an older deployment than its routes.
route_check() {
  [[ "${ROUTE_REQUIRED:-no}" == "yes" ]] || return 0
  local acct="${DEV_AWS_ACCOUNT_ID:-}" stop="the function code was not updated"
  local want apis api routes ids id integ uri exact=0
  [[ "$acct" =~ ^[0-9]{12}$ ]] || die "DEV_AWS_ACCOUNT_ID is missing or invalid; the route check cannot run ($stop)"
  want="arn:aws:lambda:${AWS_REGION}:${acct}:function:${FUNCTION_NAME}:${RELEASE_ALIASES}"
  apis="$(api_items get-api-mappings --domain-name "$ROUTE_DOMAIN")" || exit 1
  apis="$(jq -r '.ApiId // "INVALID"' <<<"$apis" | sort -u)" || die "cannot parse the API mappings of $ROUTE_DOMAIN ($stop)"
  [[ -n "$apis" ]] || die "no API is mapped to $ROUTE_DOMAIN ($stop)"
  for api in $apis; do
    [[ "$api" =~ ^[a-z0-9]+$ ]] || die "invalid API id in the mappings of $ROUTE_DOMAIN ($stop)"
    routes="$(api_items get-routes --api-id "$api")" || exit 1
    # A route without a target calls nothing. Any other target must have the form integrations/<id>.
    ids="$(jq -r '.Target // empty' <<<"$routes" | sort -u)" || die "cannot parse the routes of $ROUTE_DOMAIN ($stop)"
    for id in $ids; do
      [[ "$id" =~ ^integrations/[a-z0-9]+$ ]] || die "unknown route target under $ROUTE_DOMAIN ($stop)"
      integ="$(aws apigatewayv2 get-integration --api-id "$api" --integration-id "${id#integrations/}" --output json 2>/dev/null)" \
        || die "cannot read an API integration under $ROUTE_DOMAIN (fail closed; $stop)"
      # An AWS service integration (IntegrationSubtype) has no URI and cannot call a function.
      uri="$(jq -r 'if .IntegrationUri then .IntegrationUri elif .IntegrationSubtype then "service" else "" end' <<<"$integ" 2>/dev/null)" \
        || die "cannot parse an API integration under $ROUTE_DOMAIN ($stop)"
      [[ -n "$uri" && "$uri" != *stageVariables* ]] \
        || die "the target of an API integration under $ROUTE_DOMAIN cannot be determined (fail closed; $stop)"
      if [[ "$uri" == "$want" \
          || "$uri" == "arn:aws:apigateway:${AWS_REGION}:lambda:path/2015-03-31/functions/${want}/invocations" ]]; then
        exact=$((exact + 1))
      elif [[ "$uri" =~ (^|[^A-Za-z0-9_-])${FUNCTION_NAME}($|[^A-Za-z0-9_-]) ]]; then
        die "an API integration under $ROUTE_DOMAIN does not call alias $RELEASE_ALIASES of $FUNCTION_NAME exactly (unqualified \$LATEST, another alias, account or region); $stop"
      fi
    done
  done
  (( exact >= 1 )) || die "no API integration under $ROUTE_DOMAIN calls alias $RELEASE_ALIASES of $FUNCTION_NAME ($stop)"
  # A function URL without a qualifier serves $LATEST and bypasses the alias.
  if aws lambda get-function-url-config --function-name "$FUNCTION_NAME" --output json >/dev/null 2>"$WORK/furl"; then
    die "$FUNCTION_NAME has a function URL without a qualifier, which serves \$LATEST ($stop)"
  fi
  grep -q 'ResourceNotFoundException' "$WORK/furl" \
    || die "cannot confirm that $FUNCTION_NAME has no function URL (fail closed; $stop)"
  info "route check ok: $exact integration(s) under $ROUTE_DOMAIN call alias $RELEASE_ALIASES; no unqualified function URL"
}

# public_checks: requests after the switch that change no product data. Prints codes only, never bodies.
# PUBLIC_RESULT: passed = every check got the expected answer. failed = an answer came and it is not the expected one.
# unverified = no answer at all (network error or timeout), or still rate limited (429). none = no check is defined.
# Only passed is a success. A 429 says nothing about the new version, so it never causes a revert by itself. A 5xx seen
# earlier in the same check does: 503 then 429 stays failed. One failed check makes the whole result failed.
# Transient results (no answer, 429, 502, 503, 504) are retried at most 2 times. --max-time is above the API's 30 s limit,
# so a hanging function shows up as an HTTP 5xx answer (failed) and not as a missing answer.
# document-hub only (RPL-647): one unauthenticated call to the web alias after the switch. It passes only when the alias
# answers HTTP 401 with error UNAUTHENTICATED (the handler refuses before any data access) and ExecutedVersion is the version
# this run published (CHECK_EXPECTED_VERSION). The answer body is read from a temporary file, never printed, and deleted.
# The mcp alias is NOT covered: this check proves nothing about mcp.
# Unverified (deployed_unverified, no revert): invoke refused (for example access denied), throttled (reserved concurrency 0),
# transport errors. Failed (the usual failure rules): a function error, another version, or another answer.
hub_web_check() {
  local event="$WORK/hub-event.json" meta="$WORK/hub-meta.json" body="$WORK/hub-body.json" err="$WORK/hub-err.txt" verdict
  printf '%s' '{"httpMethod":"GET","path":"/api/v1/document-hub/documents","resource":"/api/v1/document-hub/documents","headers":{},"multiValueHeaders":{},"queryStringParameters":null,"multiValueQueryStringParameters":null,"pathParameters":null,"stageVariables":null,"requestContext":{"identity":{"sourceIp":"127.0.0.1"},"resourcePath":"/api/v1/document-hub/documents","httpMethod":"GET","path":"/api/v1/document-hub/documents","stage":"dev"},"body":null,"isBase64Encoded":false}' >"$event"
  # RPL-647 M1: requestContext.identity must be present. Without it the real handler fails with 502 (NullPointerException),
  # not the 401 this check needs.
  local attempt=0 code
  while :; do
    # m3: one SDK attempt only, so the retry count below is the only retry. JSON output for the meta file.
    if ! AWS_MAX_ATTEMPTS=1 aws lambda invoke --function-name "$FUNCTION_NAME:web" --invocation-type RequestResponse \
      --cli-binary-format raw-in-base64-out --payload "fileb://$event" --log-type None --output json "$body" >"$meta" 2>"$err"; then
      # m1: print only the error code name (for example AccessDeniedException), never the raw message.
      code="$(sed -n 's/.*(\([A-Za-z]*\)).*/\1/p' "$err" | head -n 1)"
      rm -f "$event" "$meta" "$body" "$err"
      PUBLIC_RESULT="unverified"
      info "public check: document-hub web alias NOT confirmed (no answer, rate limited or invoke refused; error code ${code:-unknown})"
      return 0
    fi
  verdict="$(python3 -I - "$meta" "$body" "$CHECK_EXPECTED_VERSION" <<'PY'
import json, sys

meta_path, body_path, expected = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    meta = json.load(open(meta_path))
except Exception:
    print("failed_unreadable_meta")
    sys.exit(0)
if meta.get("FunctionError"):
    print("failed_function_error")
    sys.exit(0)
if str(meta.get("ExecutedVersion")) != expected:
    print("failed_other_version")
    sys.exit(0)
try:
    answer = json.load(open(body_path))
    inner = json.loads(answer.get("body") or "{}")
    ok = answer.get("statusCode") == 401 and inner.get("error") == "UNAUTHENTICATED"
except Exception:
    ok = False
print("passed" if ok else "failed_other_answer")
PY
)" || verdict="failed_checker"
    # m2: only an old ExecutedVersion is retried (it can be read right after the alias move), twice, 3 seconds apart.
    if [[ "$verdict" == "failed_other_version" ]] && (( attempt < 2 )); then
      attempt=$((attempt + 1))
      sleep "${HUB_VERSION_RETRY_DELAY:-3}"
      continue
    fi
    break
  done
  rm -f "$event" "$meta" "$body" "$err"
  case "$verdict" in
    passed)
      PUBLIC_RESULT="passed"
      info "public check: document-hub web alias -> HTTP 401 UNAUTHENTICATED on version $CHECK_EXPECTED_VERSION (as expected; mcp alias not covered)"
      ;;
    *)
      PUBLIC_RESULT="failed"
      info "public check: document-hub web alias answer not as expected ($verdict; mcp alias not covered)"
      ;;
  esac
}

public_checks() {
  PUBLIC_RESULT="none"
  if [[ "$PRODUCT" == "document-hub" ]]; then
    hub_web_check
    return 0
  fi
  if (( ${#PUBLIC_CHECKS[@]} == 0 )); then
    info "public check: none defined for $PRODUCT (UNKNOWN: no evidence-backed address in the code)"
    return 0
  fi
  local item method url code body_re origin data bearer got try answer server_error total=0 pass=0 silent=0
  local -a args
  for item in "${PUBLIC_CHECKS[@]}"; do
    IFS='|' read -r method url code body_re origin data bearer <<<"$item"
    total=$((total + 1))
    args=(-sS --max-time 35 -o "$WORK/pc-body" -w '%{http_code}' -X "$method")
    if [[ -n "$origin" ]]; then args+=(-H "Origin: $origin"); fi
    if [[ -n "$bearer" ]]; then args+=(-H "Authorization: Bearer $bearer"); fi
    if [[ -n "$data" ]]; then args+=(-H 'Content-Type: application/json' --data "$data"); fi
    server_error=0
    for try in 1 2 3; do
      : >"$WORK/pc-body"
      got="$(curl "${args[@]}" "$url" 2>/dev/null)" || got="000"
      [[ "$got" =~ ^[1-9][0-9][0-9]$ ]] || got="000"
      if [[ "$got" == 5* ]]; then server_error=1; fi
      if (( try == 3 )) || [[ ! "$got" =~ ^(000|429|502|503|504)$ ]]; then break; fi
      sleep "${PUBLIC_CHECK_RETRY_DELAY:-3}"
    done
    answer="unexpected answer"
    if [[ "$got" == "000" ]]; then
      answer="no answer"
      silent=$((silent + 1))
    elif [[ "$got" == "429" ]] && (( server_error == 0 )); then
      answer="rate limited, not confirmed"
      silent=$((silent + 1))
    elif [[ "$got" == "$code" ]] && { [[ -z "$body_re" ]] || grep -qE -- "$body_re" "$WORK/pc-body"; }; then
      answer="as expected"
      pass=$((pass + 1))
    fi
    info "public check: $method $url -> HTTP $got (expected $code): $answer after $try attempt(s)"
  done
  if (( pass == total )); then
    PUBLIC_RESULT="passed"
  elif (( pass + silent == total )); then
    PUBLIC_RESULT="unverified"
  else
    PUBLIC_RESULT="failed"
  fi
}

# db_hold_needed: 0 = hold (no automatic revert), 1 = automatic revert allowed.
# Hold when the caller says the release changes DB or stored format, or when MIGRATION_PATH_REGEX matches a path changed
# since the previous live commit. An unknown previous commit with the regex set holds too (fail closed).
db_hold_needed() {
  [[ "${DB_OR_FORMAT_CHANGE:-false}" == "true" ]] && return 0
  # A product with a database and no migration regex cannot prove the absence of a DB change: hold by default (review M3).
  if [[ -z "${MIGRATION_PATH_REGEX:-}" ]]; then
    [[ "${PRODUCT_HAS_DB:-yes}" == "yes" ]] && return 0
    return 1
  fi
  [[ "${PREV_COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || return 0
  git -C "$REPO_DIR" cat-file -e "${PREV_COMMIT}^{commit}" 2>/dev/null || return 0
  local changed rc=0
  changed="$(git -C "$REPO_DIR" diff --name-only --no-renames "$PREV_COMMIT" "$TEST_SHA" 2>/dev/null)" || return 0
  grep -E -- "$MIGRATION_PATH_REGEX" >/dev/null <<<"$changed" || rc=$?
  (( rc != 1 ))
}
