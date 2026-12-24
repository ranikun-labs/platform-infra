#!/usr/bin/env bash
# DEV Lambda release (RPL-647): verified zip -> immutable S3 key -> update code -> check CodeSha256 -> publish ->
# move alias `live` with RevisionId -> verify -> on failure move alias back to the previous version.
# Default off: with LAMBDA_RELEASE_ENABLED != true this exits 0 before any AWS call.
# Not done here: Terraform apply, secret values, Gateway routing, anything on production.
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
verify_zip "$ZIP_PATH" "$EXPECTED_SHA256"
B64="$(hex_to_b64 "$EXPECTED_SHA256")"
KEY="${LAMBDA_RELEASE_KEY_PREFIX}/${PRODUCT}/${TEST_SHA}/${EXPECTED_SHA256}.zip"
export AWS_REGION

# ---- 2. S3: immutable key (commit SHA + digest). Existing key is reused only when its digest matches.
make_work_dir
ERR="$WORK/err"
META="$WORK/meta"
if aws s3api head-object --bucket "$ARTIFACT_BUCKET" --key "$KEY" --query 'Metadata.sha256' --output text \
    >"$META" 2>"$ERR"; then
  [[ "$(<"$META")" == "$EXPECTED_SHA256" ]] || die "S3 key already holds a different digest; refusing to overwrite"
  info "S3: existing object with the same digest reused"
else
  grep -qE '404|Not Found|NoSuchKey' "$ERR" \
    || die "S3 head-object failed for a reason other than not-found (not retried)"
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

# ---- 3. Record the previous alias version before any change (rollback target)
alias_read || die "cannot read alias $LAMBDA_RELEASE_ALIAS before any change (nothing changed)"
PREV_VERSION="$ALIAS_VERSION"
is_published_version "$PREV_VERSION" \
  || die "alias points at a non-numeric version ($PREV_VERSION); no rollback target (nothing changed)"
info "previous alias version recorded: $PREV_VERSION"

# ---- 4. Update $LATEST from the pinned S3 object, guarded by RevisionId
FN_REV="$(fn_config "" RevisionId)" || die "cannot read function revision (nothing changed)"
aws lambda update-function-code --function-name "$FUNCTION_NAME" --s3-bucket "$ARTIFACT_BUCKET" --s3-key "$KEY" \
  --s3-object-version "$VERSION_ID" --revision-id "$FN_REV" --output json >/dev/null 2>"$ERR" \
  || die "update-function-code failed; alias $LAMBDA_RELEASE_ALIAS unchanged (not retried)"
aws lambda wait function-updated-v2 --function-name "$FUNCTION_NAME" >/dev/null 2>"$ERR" \
  || die "function update did not finish; alias unchanged"
read -r UPDATE_STATUS CODE_SHA NEW_REV <<<"$(fn_config "" '[LastUpdateStatus,CodeSha256,RevisionId]')"
[[ "$UPDATE_STATUS" == "Successful" ]] || die "function update status is not Successful; alias unchanged"
[[ "$CODE_SHA" == "$B64" ]] || die "CodeSha256 does not match the verified zip; not published (alias unchanged)"

# ---- 5. Publish a version, guarded by the digest and RevisionId
NEW_VERSION="$(aws lambda publish-version --function-name "$FUNCTION_NAME" --code-sha256 "$B64" \
  --revision-id "$NEW_REV" --query Version --output text 2>"$ERR")" \
  || die "publish-version failed; alias unchanged (not retried)"
is_published_version "$NEW_VERSION" || die "publish-version returned a non-numeric version (alias unchanged)"
(( NEW_VERSION > PREV_VERSION )) || die "new version is not above the previous version (alias unchanged)"
[[ "$(fn_config "$NEW_VERSION" CodeSha256)" == "$B64" ]] || die "published version digest mismatch (alias unchanged)"
info "published version: $NEW_VERSION"

# ---- 6. Move alias with RevisionId. A failed write is re-read once, never retried.
alias_read || die "cannot re-read alias before the switch (nothing changed)"
[[ "$ALIAS_VERSION" == "$PREV_VERSION" ]] \
  || die "alias changed by someone else during the release (now $ALIAS_VERSION); not touched"
if ! aws lambda update-alias --function-name "$FUNCTION_NAME" --name "$LAMBDA_RELEASE_ALIAS" \
    --function-version "$NEW_VERSION" --revision-id "$ALIAS_REV" --output json >/dev/null 2>"$ERR"; then
  alias_read || die "update-alias result unknown and alias unreadable; check $LAMBDA_RELEASE_ALIAS manually (not retried)"
  case "$ALIAS_VERSION" in
    "$NEW_VERSION")
      info "update-alias reported an error but the alias already points at $NEW_VERSION; verifying" ;;
    "$PREV_VERSION")
      die "alias switch refused (revision conflict or error); alias still at $PREV_VERSION (not retried)" ;;
    *)
      die "alias changed to $ALIAS_VERSION during the switch; not touched further (not retried)" ;;
  esac
fi
info "alias $LAMBDA_RELEASE_ALIAS moved to $NEW_VERSION; verifying"

# ---- 7. Status check after the switch. Any failure reverts to the recorded previous version.
if verify_live "$NEW_VERSION" "$B64"; then
  info "RELEASED: alias $LAMBDA_RELEASE_ALIAS -> $NEW_VERSION (previous $PREV_VERSION)"
  exit 0
fi
echo "FAIL: post-switch check failed; reverting only if the alias is still at $NEW_VERSION" >&2
rc=0
rollback_to "$PREV_VERSION" "$NEW_VERSION" || rc=$?
case "$rc" in
  0)
    echo "FAIL: release reverted; alias $LAMBDA_RELEASE_ALIAS is back at $PREV_VERSION" >&2
    exit 1 ;;
  3)
    echo "FAIL: alias is at $ALIAS_VERSION, not the version this run published. Not touched. Manual check required." >&2
    exit 2 ;;
  *)
    echo "FAIL: release failed and the revert also failed. Manual action required." >&2
    exit 2 ;;
esac
