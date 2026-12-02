#!/usr/bin/env bash
# The live detection test (design D9 of add-runtime-security), with nobody at a terminal: in the
# throwaway namespace falco-test it starts a root busybox pod whose name is new in every run, runs
# id, a marked shell without a terminal and a marked shell through a pseudo-terminal, and passes
# only if this pod's alerts reach Falco's output and Falcosidekick's counters. It also proves that
# no other pod can reach Falcosidekick or Falco's webserver. falco-test is deleted at the end, also
# after a failure or Ctrl+C.
#
# Usage: scripts/runtime-security/test-runtime-detection.sh
# Output: PASS/FAIL lines (scripts/lib/report.sh format) for falco-ready, rules-loaded,
#   sidekick-ping, detect-shell-and-root, no-shell-alert-without-tty, sidekick-counted and
#   sidekick-isolated, then the summary; with VERIFY_ROWS set, one JSON row per check.
# Exit codes: 0 every check passed; 1 a check failed (a failed preflight check stops the run
#   before anything is created); 130 interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

(($# == 0)) || die 2 "usage: test-runtime-detection.sh"
load_versions "${RS_KEYS[@]}"
require_cmd kubectl python3 yq docker script
require_cluster
exec python3 "$ROOT/scripts/runtime-security/runtime_check.py" test
