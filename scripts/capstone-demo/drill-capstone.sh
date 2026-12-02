#!/usr/bin/env bash
# Run the canary drill on the demo app (design D10): split, promote, manual abort, automatic
# abort on injected errors, then restore production to the release recorded in releases/.
#
# Usage: scripts/capstone-demo/drill-capstone.sh
# Exit codes: 0 every step passed and production is Healthy on the recorded release; 1 a step
#   failed (named); 2 usage; 130 interrupted (after the restore).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" drill "$@"
