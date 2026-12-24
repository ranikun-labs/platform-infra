#!/usr/bin/env bash
# DEV Lambda rollback only (RPL-647): moves alias `live` to an already published version. Never touches $LATEST or code.
# Default off: with LAMBDA_RELEASE_ENABLED != true this exits 0 before any AWS call.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

validate_gate
if [[ "$GATE_ENABLED" != "true" ]]; then
  info "OFF: LAMBDA_RELEASE_ENABLED is not true. No AWS call made."
  exit 0
fi
[[ "$MODE" == "rollback" ]] || die "rollback.sh runs only in rollback mode"

# ---- 1. Target must be a numeric published version. $LATEST and any other text are refused before AWS.
TARGET="${ROLLBACK_VERSION:-}"
is_published_version "$TARGET" || die "rollback_version must be a published version number (\$LATEST and other values are refused)"
[[ "$(fn_config "$TARGET" State 2>/dev/null || true)" == "Active" ]] \
  || die "version $TARGET is not found or not Active (nothing changed)"

# ---- 2. Already there, or move alias with RevisionId (no retry)
alias_read || die "cannot read alias $LAMBDA_RELEASE_ALIAS (nothing changed)"
PREV_VERSION="$ALIAS_VERSION"
if [[ "$PREV_VERSION" == "$TARGET" ]]; then
  info "alias $LAMBDA_RELEASE_ALIAS already points at $TARGET; nothing to do"
  record_state already_at_target
  exit 0
fi
info "alias $LAMBDA_RELEASE_ALIAS: $PREV_VERSION -> $TARGET"
if rollback_to "$TARGET" ""; then
  info "ROLLED BACK: alias $LAMBDA_RELEASE_ALIAS -> $TARGET (was $PREV_VERSION)"
  record_state rolled_back
  exit 0
fi
exit 2
