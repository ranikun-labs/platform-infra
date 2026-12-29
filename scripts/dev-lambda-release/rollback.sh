#!/usr/bin/env bash
# DEV Lambda rollback only (RPL-647, document-hub RPL-633): moves every release alias to one already published version. Never touches $LATEST or code.
# No DB check: an old version may not fit the current schema or stored format. The person who runs it decides (docs 4절).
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
# RPL-647: the target must be Active (and SnapStart optimized when on) before any alias moves; it waits a bounded time.
wait_version_active "$TARGET" 300 || die "version $TARGET is not found or not Active ($WAIT_REASON) (nothing changed)"

# ---- 2. Already there, or move every alias with RevisionId (no retry). All aliases must point at one version first.
declare -a ATTEMPTED=()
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
# Configuration of the target version must equal the version now live (CONFIG_FIELDS in lib.sh). The
# environment is part of each published version, so a different setting would come back with the old code. Differences
# stop the rollback unless the caller gives an explicit confirmation (rollback_confirm_config_diff=true).
FP_TARGET="$(config_fp "$TARGET")"
FP_CURRENT="$(config_fp "$PREV_VERSION")"
if ! config_same "target $TARGET" "$FP_TARGET" "live version $PREV_VERSION" "$FP_CURRENT"; then
  [[ "${ROLLBACK_CONFIRM_CONFIG_DIFF:-false}" == "true" ]] \
    || die "configuration of version $TARGET differs from the live version $PREV_VERSION; not rolled back (nothing changed). A person must confirm with rollback_confirm_config_diff=true"
  info "configuration differs; continuing because rollback_confirm_config_diff=true was given"
fi
info "$(alias_subject): $PREV_VERSION -> $TARGET"
# From here on every exit without a recorded state is failed_manual_required (review m1).
install_exit_handler
WRITE_STARTED=1
for alias_name in $RELEASE_ALIASES; do
  ATTEMPTED+=("$alias_name")
  rc=0
  rollback_to "$alias_name" "$TARGET" "" || rc=$?
  if (( rc != 0 )); then
    # Several aliases: every alias a write was issued for goes back to the previous version (an alias whose result is
    # unknown included, and only while it is at the target). A single alias keeps its earlier behavior: no second write.
    if is_multi_alias; then
      echo "ROLLBACK PARTIAL: alias $alias_name did not complete; putting back every alias already written" >&2
      rc2=0
      undo_attempted "$PREV_VERSION" "$TARGET" || rc2=$?
      if (( rc2 == 0 )); then
        echo "ROLLBACK FAILED: the rollback to $TARGET did not complete; $(alias_subject) $(pick is are) back at $PREV_VERSION. Manual check required." >&2
      else
        echo "ROLLBACK FAILED: not every alias is back at $PREV_VERSION. Manual action required; see the state of each alias." >&2
      fi
      print_alias_states
    fi
    exit 2
  fi
done
info "ROLLED BACK: $(alias_subject) -> $TARGET (was $PREV_VERSION)"
record_state rolled_back
exit 0
