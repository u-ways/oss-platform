#!/usr/bin/env bash
# Check the installed progressive-delivery layer on the live cluster, read-only (the spec's
# "Read-only verification with stable check ids" of add-progressive-delivery): one PASS or FAIL
# row per check id through report.sh, and a JSON row each with VERIFY_ROWS set, so the capstone's
# `verify` can register it as a rows layer. The checks are in verify-lib.sh.
#
# Usage: scripts/progressive-delivery/verify-progressive-delivery.sh
# Exit codes: 0 every check passed; 1 a check failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/verify-lib.sh
source "$ROOT/scripts/progressive-delivery/verify-lib.sh"

(($# == 0)) || die 2 "usage: verify-progressive-delivery.sh"
load_versions ARGO_ROLLOUTS_VERSION
require_cmd kubectl kubectl-argo-rollouts jq yq curl
require_cluster
for id in "${VERIFY_CHECKS[@]}"; do
  check "$id" "check_${id//-/_}"
done
report_exit
