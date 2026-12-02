#!/usr/bin/env bash
# The interactive Falco demo (design D9 of add-runtime-security): a root shell in a fresh pod
# falco-demo-<run id> in falco-test, attached to the operator's terminal. When the shell exits it
# prints that pod's alerts in the format of `just show-alerts` and deletes falco-test. Without a
# terminal it stops at once and points to `just test-runtime-detection`.
#
# Usage: scripts/runtime-security/start-falco-demo.sh
# Exit codes: 0 both platform rules alerted for the demo pod; 1 a step failed or an alert did not
#   arrive; 2 standard input is not a terminal (nothing was created); 130 interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

(($# == 0)) || die 2 "usage: start-falco-demo.sh"
[[ -t 0 ]] || die 2 "start-falco-demo needs a terminal; use just test-runtime-detection for unattended runs"
load_versions "${RS_KEYS[@]}"
require_cmd kubectl python3
require_cluster
exec python3 "$ROOT/scripts/runtime-security/runtime_check.py" demo
