#!/usr/bin/env bash
# DEV Lambda rollback only (RPL-647, document-hub RPL-633): moves every release alias to one already published version. Never touches $LATEST or code.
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

# ---- 2. Already there, or move every alias with RevisionId (no retry). All aliases must point at one version first.
declare -a SWITCHED=()
PREV_VERSION=""
START_STATES=""
for alias_name in $RELEASE_ALIASES; do
  alias_read "$alias_name" || die "cannot read alias $alias_name (nothing changed)"
  START_STATES+="$alias_name=$ALIAS_VERSION "
  if [[ -z "$PREV_VERSION" ]]; then
    PREV_VERSION="$ALIAS_VERSION"
  fi
  [[ "$ALIAS_VERSION" == "$PREV_VERSION" ]] \
    || die "aliases do not point at the same version ($START_STATES); not guessing (nothing changed)"
done
if [[ "$PREV_VERSION" == "$TARGET" ]]; then
  info "$(alias_subject) already $(pick points point) at $TARGET; nothing to do"
  record_state already_at_target
  exit 0
fi
info "$(alias_subject): $PREV_VERSION -> $TARGET"
for alias_name in $RELEASE_ALIASES; do
  rc=0
  rollback_to "$alias_name" "$TARGET" "" || rc=$?
  if (( rc != 0 )); then
    # A later alias failed: the ones already moved go back to the previous version (only while they are at the target).
    if (( ${#SWITCHED[@]} > 0 )); then
      echo "ROLLBACK PARTIAL: alias $alias_name did not move; reverting the aliases already moved" >&2
      rc2=0
      revert_moved "$PREV_VERSION" "$TARGET" || rc2=$?
      if (( rc2 == 0 )); then
        echo "ROLLBACK FAILED: the rollback to $TARGET did not complete; $(alias_subject) $(pick is are) back at $PREV_VERSION. Manual check required." >&2
      else
        echo "ROLLBACK FAILED: the revert of the moved aliases also failed. Manual action required." >&2
      fi
      print_alias_states
    fi
    exit 2
  fi
  SWITCHED+=("$alias_name")
done
info "ROLLED BACK: $(alias_subject) -> $TARGET (was $PREV_VERSION)"
record_state rolled_back
exit 0
