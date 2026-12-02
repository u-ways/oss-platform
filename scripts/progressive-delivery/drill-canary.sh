#!/usr/bin/env bash
# Run the canary drill (design D12 of add-progressive-delivery) on the platform cluster: the Python
# drill in scripts/progressive-delivery/drill.py, started with the dedicated kubeconfig that
# scripts/lib/kube.sh exports. It takes about 10 minutes and writes its evidence summary to
# .evidence/progressive-delivery/<UTC timestamp>.md.
#
# Usage: scripts/progressive-delivery/drill-canary.sh [component] [namespace]
#   component  a rollout-service component with a production record under releases/ (default
#              rollout-drill, whose project `just apply-drill` creates)
#   namespace  its OpenChoreo namespace (default "default")
# Environment: DRILL_PATH, DRILL_VERSION_KEY, VERIFY_ROWS (see drill.py)
# Exit codes: 0 every check passed and the record was restored; 1 a check failed (named);
#   2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# <= 2)) || die 2 "usage: drill-canary.sh [component] [namespace]"
for arg in "$@"; do
  [[ "$arg" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || die 2 "usage: drill-canary.sh [component] [namespace] (DNS labels)"
done
require_cmd python3 kubectl kubectl-argo-rollouts yq jq
require_cluster
export OSS_PD_ROOT="${OSS_PD_ROOT:-$ROOT}"
exec python3 -B "$ROOT/scripts/progressive-delivery/drill.py" "$@"
