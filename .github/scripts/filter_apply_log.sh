#!/usr/bin/env bash
# Print a terraform apply log without output values.
#
# Usage: filter_apply_log.sh <log-file> <apply-exit-status>
#
# Success (status 0): only the "Apply complete!" summary line. The Outputs block is never printed.
# Failure (status != 0): every "Error:" block with its body, so the cause (for example a state lock conflict) is
#   visible. Output sections are never printed. Trade-off: an error body can contain values, so it is printed
#   only on failure, and only that block.
set -euo pipefail

log="$1"
status="$2"

if [[ "$status" == "0" ]]; then
  grep -E '^Apply complete!' "$log" || true
  exit 0
fi

# Plain form: "Error: ..." starts a block. Boxed form (when color or a box is used): "│ Error: ..." inside "╷ ... ╵".
# The block ends at the box close, at an Outputs section, or at the summary line.
awk '
  /^(│ )?Error: / { printing = 1 }
  /^(╵|Outputs:|Apply complete!)/ { printing = 0 }
  printing
' "$log"
