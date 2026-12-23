#!/usr/bin/env bash
# Gate for the DEV Lambda release (RPL-647). Static checks only, no AWS call.
# Writes enabled=true|false to $GITHUB_OUTPUT when that variable is set. A disabled gate is not a failure.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

validate_gate
info "gate: enabled=$GATE_ENABLED product=$PRODUCT mode=$MODE"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "enabled=$GATE_ENABLED" >>"$GITHUB_OUTPUT"
fi
