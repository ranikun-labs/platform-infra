#!/usr/bin/env bash
# DEV Lambda release (RPL-647): verified zip -> immutable S3 key -> update code -> check CodeSha256 -> publish ->
# move each release alias (live; web then mcp for document-hub) with RevisionId -> verify -> read-only public checks ->
# on failure move the moved aliases back (not when the release changes DB or stored format: that stops for a human).
# Default off: with LAMBDA_RELEASE_ENABLED != true this exits 0 before any AWS call.
# Not done here: Terraform apply, secret values, Gateway routing changes, anything on production.
#
# Order of writes: every read-only guard runs first (aliases, route, configuration, DB gate). Nothing is written before them.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

validate_gate
if [[ "$GATE_ENABLED" != "true" ]]; then
  info "OFF: LAMBDA_RELEASE_ENABLED is not true. No AWS call made."
  exit 0
fi
[[ "$MODE" == "release" ]] || die "release.sh runs only in release mode"

# ---- 1. Inputs and zip (local only, nothing written yet)
ZIP_PATH="${ZIP_PATH:-}"
[[ -f "$ZIP_PATH" && ! -L "$ZIP_PATH" ]] || die "zip file is missing or is a symlink"
EXPECTED_SHA256="${EXPECTED_SHA256:-}"
[[ "$EXPECTED_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "expected SHA-256 must be 64 lowercase hex characters"
ARTIFACT_BUCKET="${ARTIFACT_BUCKET:-}"
[[ "$ARTIFACT_BUCKET" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || die "artifact bucket name is invalid"
[[ "${AWS_REGION:-}" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]] || die "AWS region is invalid"
[[ "$(basename "$ZIP_PATH")" =~ ^[A-Za-z0-9._-]+\.zip$ ]] || die "zip file name must match ^[A-Za-z0-9._-]+\\.zip$"
DB_OR_FORMAT_CHANGE="${DB_OR_FORMAT_CHANGE:-}"
[[ -z "$DB_OR_FORMAT_CHANGE" || "$DB_OR_FORMAT_CHANGE" == "true" || "$DB_OR_FORMAT_CHANGE" == "false" ]] \
  || die "db_or_format_change must be true or false"
# New products must state both DB inputs explicitly (review M3). Older products: an empty value counts as false.
if [[ "$NEW_PRODUCT" == "yes" ]]; then
  [[ -n "$DB_OR_FORMAT_CHANGE" ]] || die "$PRODUCT: db_or_format_change must be given explicitly (true or false); nothing changed"
  [[ -n "${MIGRATION_PATH_REGEX:-}" ]] || die "$PRODUCT: migration_path_regex must not be empty; nothing changed"
fi
DB_OR_FORMAT_CHANGE="${DB_OR_FORMAT_CHANGE:-false}"
RELEASE_CONFIRM_CONFIG_DIFF="${RELEASE_CONFIRM_CONFIG_DIFF:-false}"
[[ "$RELEASE_CONFIRM_CONFIG_DIFF" == "true" || "$RELEASE_CONFIRM_CONFIG_DIFF" == "false" ]] \
  || die "release_confirm_config_diff must be true or false"
verify_zip "$ZIP_PATH" "$EXPECTED_SHA256"
if [[ "$BUILDER_MANIFEST" == "yes" || -n "${MANIFEST_PATH:-}" ]]; then
  verify_manifest "${MANIFEST_PATH:-}" "$ZIP_PATH" "$EXPECTED_SHA256" "$TEST_SHA"
fi
B64="$(hex_to_b64 "$EXPECTED_SHA256")"
install_exit_handler
make_work_dir

# ---- 1b. Guards before any write: newer commit on dev, and DB migrations not applied yet.
# A superseded run (newer commit descends from test_sha) exits 0 with a skip state. A blocked run is a failure.
rc=0
check_dev_tip || rc=$?
if (( rc == 10 )); then
  info "SUPERSEDED: dev is at $SUPERSEDED_BY, which descends from $TEST_SHA; this run tested $TEST_SHA. Nothing was uploaded or deployed."
  record_state superseded
  exit 0
fi
rc=0
db_gate || rc=$?
if (( rc == 10 )); then
  echo "FAIL: blocked by the DB migration gate. Nothing was uploaded or deployed. Run the migration, confirm the applied SHA, then re-run." >&2
  record_state blocked_db_migration
  exit 1
fi
KEY="${LAMBDA_RELEASE_KEY_PREFIX}/${PRODUCT}/${TEST_SHA}/${EXPECTED_SHA256}.zip"
export AWS_REGION

# ---- 1c. Read-only preflight (RPL-647 additions). Stops before the first write (S3 upload included).
# Every release alias must exist (this tool never creates an alias) and start at one numeric version.
declare -A ALIAS_REVS=()
ATTEMPTED=()
START_STATES=""
PREV_VERSION=""
for alias_name in $RELEASE_ALIASES; do
  alias_read "$alias_name" \
    || die "alias $alias_name is missing or unreadable on $FUNCTION_NAME. This tool never creates aliases; a published version and an alias must exist first (nothing changed)"
  START_STATES+="$alias_name=$ALIAS_VERSION "
  if [[ -z "$PREV_VERSION" ]]; then
    PREV_VERSION="$ALIAS_VERSION"
  fi
  [[ "$ALIAS_VERSION" == "$PREV_VERSION" ]] \
    || die "aliases do not start at the same version ($START_STATES); not guessing (nothing changed)"
done
is_published_version "$PREV_VERSION" \
  || die "alias points at a non-numeric version ($PREV_VERSION); no rollback target (nothing changed)"
info "previous alias version recorded: $PREV_VERSION"

# Route: the public API must already call the alias (route_check stops otherwise, see lib.sh).
route_check

# Configuration: the live version and $LATEST must have the same settings (CONFIG_FIELDS in lib.sh). A changed setting
# would go live with the new code, so the release stops unless release_confirm_config_diff=true. Values are never printed.
FP_PREV="$(config_fp "$PREV_VERSION")"
FP_LATEST="$(config_fp "")"
config_gate "live-version $PREV_VERSION" "$FP_PREV" "\$LATEST" "$FP_LATEST" \
  || die "the configuration of \$LATEST differs from live version $PREV_VERSION; not publishing (nothing changed)"
info "configuration check done: \$LATEST against live version $PREV_VERSION"

# Commit of the live version (from the description written at its publish). Used by the DB hold rule only.
PREV_DESC="$(fn_config "$PREV_VERSION" Description 2>/dev/null || true)"
PREV_COMMIT=""
if [[ "$PREV_DESC" =~ commit=([0-9a-f]{40}) ]]; then
  PREV_COMMIT="${BASH_REMATCH[1]}"
fi
HOLD=0
if db_hold_needed; then
  HOLD=1
  info "DB or stored-format change declared, found or not ruled out: automatic revert is off; a failed check stops for a human"
fi

# ---- 2. S3: immutable key (commit SHA + digest). Existing key is reused only when its digest matches.
ERR="$WORK/err"
META="$WORK/meta"
if aws s3api head-object --bucket "$ARTIFACT_BUCKET" --key "$KEY" --query 'Metadata.sha256' --output text \
    >"$META" 2>"$ERR"; then
  [[ "$(<"$META")" == "$EXPECTED_SHA256" ]] || die "S3 key already holds a different digest; refusing to overwrite"
  info "S3: existing object with the same digest reused"
else
  grep -qE '404|Not Found|NoSuchKey' "$ERR" \
    || die "S3 head-object failed for a reason other than not-found (not retried)"
  UPLOAD_STARTED=1
  aws s3api put-object --bucket "$ARTIFACT_BUCKET" --key "$KEY" --body "$ZIP_PATH" \
    --metadata "sha256=$EXPECTED_SHA256" --checksum-algorithm SHA256 --checksum-sha256 "$B64" \
    --output json >/dev/null 2>"$ERR" || die "S3 upload failed (not retried)"
  info "S3: uploaded to immutable key"
fi
aws s3api head-object --bucket "$ARTIFACT_BUCKET" --key "$KEY" --query VersionId --output text >"$META"
VERSION_ID="$(<"$META")"
[[ -n "$VERSION_ID" && "$VERSION_ID" != "None" ]] \
  || die "bucket versioning is off; a pinned object version is required (nothing changed in Lambda)"
aws s3api head-object --bucket "$ARTIFACT_BUCKET" --key "$KEY" --version-id "$VERSION_ID" \
  --query 'Metadata.sha256' --output text >"$META"
[[ "$(<"$META")" == "$EXPECTED_SHA256" ]] || die "S3 object digest does not match after upload"

# ---- 3. Update $LATEST from the pinned S3 object, guarded by RevisionId
# The route is checked again as the last read before this write (review M1): while an API calls $LATEST, this write is public.
FN_REV="$(fn_config "" RevisionId)" || die "cannot read function revision (the function code was not updated)"
route_check
WRITE_STARTED=1
aws lambda update-function-code --function-name "$FUNCTION_NAME" --s3-bucket "$ARTIFACT_BUCKET" --s3-key "$KEY" \
  --s3-object-version "$VERSION_ID" --revision-id "$FN_REV" --output json >/dev/null 2>"$ERR" \
  || die "update-function-code failed; $(alias_subject) unchanged (not retried)"
aws lambda wait function-updated-v2 --function-name "$FUNCTION_NAME" >/dev/null 2>"$ERR" \
  || die "function update did not finish; alias unchanged"
read -r UPDATE_STATUS CODE_SHA NEW_REV <<<"$(fn_config "" '[LastUpdateStatus,CodeSha256,RevisionId]')"
[[ "$UPDATE_STATUS" == "Successful" ]] || die "function update status is not Successful; alias unchanged"
[[ "$CODE_SHA" == "$B64" ]] || die "CodeSha256 does not match the verified zip; not published (alias unchanged)"

# ---- 4. Publish a version with the commit and package digest in its description (env is copied with the version).
NEW_VERSION="$(aws lambda publish-version --function-name "$FUNCTION_NAME" --code-sha256 "$B64" \
  --revision-id "$NEW_REV" --description "commit=$TEST_SHA package_sha256=$EXPECTED_SHA256" \
  --query Version --output text 2>"$ERR")" \
  || die "publish-version failed; alias unchanged (not retried)"
is_published_version "$NEW_VERSION" || die "publish-version returned a non-numeric version (alias unchanged)"
[[ "$(fn_config "$NEW_VERSION" CodeSha256)" == "$B64" ]] || die "published version digest mismatch (alias unchanged)"
info "published version: $NEW_VERSION"
# RPL-647: no alias moves until the published version is Active (and SnapStart optimized when it is on).
# Failed, timeout or a read error stops here with every alias unchanged. Same-version reruns pass through this too.
wait_version_active "$NEW_VERSION" 600 || die "published version $NEW_VERSION is not ready ($WAIT_REASON); alias unchanged (nothing switched)"
info "version $NEW_VERSION is Active"
# Success needs a passed public check (review M2). Not confirmed = deployed_unverified, exit 1: the alias stays where it is
# and a person decides. Returns only when the check passed or failed; the caller handles failed.
public_checks_or_stop() {
  CHECK_EXPECTED_VERSION="$1"
  public_checks
  [[ "$PUBLIC_RESULT" == "none" || "$PUBLIC_RESULT" == "unverified" ]] || return 0
  local why="the public check got no usable answer (no answer, rate limited or invoke refused)"
  if [[ "$PUBLIC_RESULT" == "none" ]]; then why="no public check is defined for $PRODUCT"; fi
  echo "FAIL: NOT VERIFIED: $(alias_subject) -> $1 (previous $PREV_VERSION); $why. This is not a success. Nothing was reverted." >&2
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "### $PRODUCT: version $1 is live but NOT verified ($why)" >>"$GITHUB_STEP_SUMMARY"
  fi
  record_state deployed_unverified
  exit 1
}

if (( NEW_VERSION == PREV_VERSION )); then
  # Same artifact published again: Lambda returns the current version. Every alias must already serve it, and the public
  # check must pass: a re-run of a deployed_unverified release must not turn green.
  same_all=1
  for alias_name in $RELEASE_ALIASES; do
    verify_live "$alias_name" "$PREV_VERSION" "$B64" || same_all=0
  done
  (( same_all == 1 )) || die "same version number but the alias or its code differs from this artifact (alias unchanged)"
  info "ALREADY DEPLOYED: $(alias_subject) already $(pick points point) at version $PREV_VERSION with this artifact. No alias change made."
  public_checks_or_stop "$PREV_VERSION"
  if [[ "$PUBLIC_RESULT" != "passed" ]]; then
    echo "FAIL: public check failed for the version that was already live. This run moved no alias, so it reverts nothing." >&2
    record_state failed_manual_required
    exit 2
  fi
  info "$CHECK_LIMIT"
  record_state already_deployed
  exit 0
fi
(( NEW_VERSION > PREV_VERSION )) || die "new version is not above the previous version (alias unchanged)"

# The published version must carry the same configuration as the live version before any switch.
FP_NEW="$(config_fp "$NEW_VERSION")"
config_gate "live-version $PREV_VERSION" "$FP_PREV" "new-version $NEW_VERSION" "$FP_NEW" \
  || die "the new version's configuration differs from live version $PREV_VERSION; alias not moved (nothing switched)"
# A confirmed difference covers only the settings of $LATEST seen before the write, not a later change during this run.
config_same "\$LATEST before the write" "$FP_LATEST" "new version $NEW_VERSION" "$FP_NEW" \
  || die "the configuration changed during the release; alias not moved (nothing switched)"

# ---- 5. Move alias with RevisionId. A failed write is re-read once, never retried.
# Second latest-commit check right before the switch: a push may have landed during the upload and publish.
rc=0
check_dev_tip || rc=$?
if (( rc == 10 )); then
  info "SUPERSEDED before the switch: dev is at $SUPERSEDED_BY. Version $NEW_VERSION was published but the $(pick "alias was" "aliases were") NOT moved."
  record_state superseded
  exit 0
fi
# Every alias is checked and its RevisionId kept before the first write. Any change makes the whole release stop.
for alias_name in $RELEASE_ALIASES; do
  alias_read "$alias_name" || die "cannot re-read alias $(alias_tag "$alias_name")before the switch (nothing changed)"
  [[ "$ALIAS_VERSION" == "$PREV_VERSION" ]] \
    || die "alias $(alias_tag "$alias_name")changed by someone else during the release (now $ALIAS_VERSION); not touched"
  ALIAS_REVS[$alias_name]="$ALIAS_REV"
done

# Failure during the switch. A single alias has nothing else that could have moved: stop as before.
# Several aliases: every alias a write was issued for is put back (including one whose result is unknown). Nothing is
# reported as deployed.
switch_fail() {
  if ! is_multi_alias; then
    die "$1"
  fi
  echo "FAIL: $1" >&2
  local rc=0
  undo_attempted "$PREV_VERSION" "$NEW_VERSION" || rc=$?
  finish_revert "$rc"
}

# Outcome after aliases were moved and then a failure: 0 = all back (failure, exit 1), otherwise exit 2 with each alias's state.
finish_revert() {
  local rc="$1" cur="${ALIAS_VERSION:-unknown}"
  if (( rc == 0 )); then
    echo "FAIL: release reverted; $(alias_subject) $(pick is are) back at $PREV_VERSION (not deployed)" >&2
    record_state reverted
    exit 1
  fi
  if (( rc == 3 )); then
    if is_multi_alias; then
      echo "FAIL: an alias is not at the version this run published. Not touched. Manual check required." >&2
    else
      echo "FAIL: alias is at $cur, not the version this run published. Not touched. Manual check required." >&2
    fi
  else
    echo "FAIL: release failed and the revert also failed. Manual action required." >&2
  fi
  print_alias_states
  exit 2
}

# Moves each alias in order with its own RevisionId. A failed write is re-read once and never retried.
for alias_name in $RELEASE_ALIASES; do
  ATTEMPTED+=("$alias_name")
  if ! aws lambda update-alias --function-name "$FUNCTION_NAME" --name "$alias_name" \
      --function-version "$NEW_VERSION" --revision-id "${ALIAS_REVS[$alias_name]}" --output json >/dev/null 2>"$ERR"; then
    alias_read "$alias_name" || switch_fail "update-alias result unknown and alias unreadable; check $alias_name manually (not retried)"
    case "$ALIAS_VERSION" in
      "$NEW_VERSION")
        info "update-alias reported an error but the alias already points at $NEW_VERSION; verifying" ;;
      "$PREV_VERSION")
        switch_fail "alias switch refused (revision conflict or error); alias still at $PREV_VERSION (not retried)" ;;
      *)
        switch_fail "alias changed to $ALIAS_VERSION during the switch; not touched further (not retried)" ;;
    esac
  fi
  info "alias $alias_name moved to $NEW_VERSION; verifying"
done

# ---- 6. Status check after the switch, then read-only public checks. Any failure reverts the moved aliases to the
# recorded previous version, unless a hold applies (DB or stored-format change, or configuration differs).
# fail_after_switch REASON: the hold or the configuration check stops with exit 2 (nothing reverted). Otherwise revert.
fail_after_switch() {
  echo "FAIL: $1" >&2
  if (( HOLD == 1 )); then
    echo "NO AUTOMATIC REVERT: this release changes DB or stored format, or that cannot be ruled out (migration_path_regex empty, unknown previous commit). A person decides: alias is at $NEW_VERSION." >&2
    print_alias_states
    record_state failed_manual_required
    exit 2
  fi
  local fp_cur rc=0
  fp_cur="$(config_fp "$NEW_VERSION")" || exit 2 # the exit handler records failed_manual_required
  if ! config_same "live-version $PREV_VERSION" "$FP_PREV" "current alias version $NEW_VERSION" "$fp_cur" 2>/dev/null; then
    echo "NO AUTOMATIC REVERT: the configuration of version $NEW_VERSION differs from $PREV_VERSION. A person decides (rollback_confirm_config_diff)." >&2
    print_alias_states
    record_state failed_manual_required
    exit 2
  fi
  echo "FAIL: reverting only if the alias is still at $NEW_VERSION" >&2
  undo_attempted "$PREV_VERSION" "$NEW_VERSION" || rc=$?
  finish_revert "$rc"
}

ok=1
for alias_name in $RELEASE_ALIASES; do
  verify_live "$alias_name" "$NEW_VERSION" "$B64" || ok=0
done
if (( ok == 0 )); then
  fail_after_switch "post-switch status check failed"
fi
FIRST_ALIAS="${RELEASE_ALIASES%% *}"
alias_read "$FIRST_ALIAS" || fail_after_switch "post-switch read failed"
LIVE_VERSION="$ALIAS_VERSION"
LIVE_DESC="$(fn_config "$LIVE_VERSION" Description 2>/dev/null || echo unknown)"
LIVE_SHA="$(fn_config "$LIVE_VERSION" CodeSha256 2>/dev/null || echo unknown)"
if [[ "$LIVE_SHA" == "$B64" ]]; then LIVE_SHA_STATE="matches the verified zip"; else LIVE_SHA_STATE="DOES NOT MATCH"; fi
info "live summary: $FIRST_ALIAS -> version $LIVE_VERSION, description: $LIVE_DESC, package digest $LIVE_SHA_STATE"
[[ "$LIVE_SHA" == "$B64" ]] || fail_after_switch "live version digest does not match the verified zip"
public_checks_or_stop "$NEW_VERSION"
if [[ "$PUBLIC_RESULT" != "passed" ]]; then
  fail_after_switch "public check failed (the answer was not the expected one, see above)"
fi
info "RELEASED: $(alias_subject) -> $NEW_VERSION (previous $PREV_VERSION); public check: $PUBLIC_RESULT"
info "$CHECK_LIMIT"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### $PRODUCT: released to version $NEW_VERSION"
    echo "- commit: \`$TEST_SHA\`, package sha256: \`$EXPECTED_SHA256\`"
    echo "- live alias: $RELEASE_ALIASES -> $NEW_VERSION (previous $PREV_VERSION)"
    echo "- public check: $PUBLIC_RESULT"
    echo "- $CHECK_LIMIT"
  } >>"$GITHUB_STEP_SUMMARY"
fi
record_state deployed
exit 0
