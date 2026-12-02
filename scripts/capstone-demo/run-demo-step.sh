#!/usr/bin/env bash
# Run the cluster side of one demo step (design D12), reusing the check and drill code.
#
# Usage: scripts/capstone-demo/run-demo-step.sh <step>   (see just run-demo)
# Exit codes: 0 the step ran; 1 it failed; 2 an unknown step.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" demo-step "$@"
