#!/usr/bin/env bash
# Run the named server-side verify layers one at a time and print their rows as JSON
# between the marker lines (design D3); `just verify` calls it from the workstation.
#
# Usage: scripts/capstone-demo/verify-layers.sh [layer…]   (default: every server and any layer)
# Exit codes: 0 no check failed; 1 a check failed; 2 an unknown or workstation-only layer; 130 interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" verify-layers "$@"
