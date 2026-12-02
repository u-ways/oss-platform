#!/usr/bin/env bash
# Run one command of the capstone proof (add-capstone-demo design D4): the standard-library Python
# in scripts/capstone-demo/, started from the repository root with the system python3.
#
# Usage: scripts/capstone-demo/capstone.sh <command> [args…]   (commands: see capstone.py)
# Exit codes: the command's: 0 success; 1 a check or stage failed; 2 usage; 130 interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

require_cmd python3
cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" "$@"
