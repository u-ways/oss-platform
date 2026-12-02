#!/usr/bin/env bash
# Verify the runtime-security layer on the live cluster (design D9 of add-runtime-security):
# one PASS, FAIL or SKIP line per stable check ID, in this order: falco-ready, falco-driver,
# rules-loaded, sidekick-ping, no-exposure, system-namespaces-covered, guardrails-admit,
# guardrails-audit-clean, noise-budget, detect-shell-and-root, no-shell-alert-without-tty,
# sidekick-counted, sidekick-isolated, exempt-system-namespace, exempt-node-process and
# forwarding. The live checks use the throwaway namespace falco-test, which is deleted at the end.
#
# Usage: scripts/runtime-security/verify-runtime-security.sh
# Environment: VERIFY_ROWS (a file: one v1 JSON row per check is appended; on the server only)
# Exit codes: 0 every check passed or was skipped; 1 a check failed; 130 interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

(($# == 0)) || die 2 "usage: verify-runtime-security.sh"
load_versions "${RS_KEYS[@]}"
require_cmd kubectl python3 yq docker script
require_cluster
exec python3 "$ROOT/scripts/runtime-security/runtime_check.py" verify
