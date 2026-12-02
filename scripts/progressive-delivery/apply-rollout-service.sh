#!/usr/bin/env bash
# Apply the layer's platform objects (design D4, D5, D10 and D11 of add-progressive-delivery), in
# order: the cluster agent's Rollout role, the success-rate ClusterAnalysisTemplate, the
# rollout-service PodMonitor, then the rollout-service ClusterComponentType after a server-side
# dry run, so a type the OpenChoreo webhook rejects changes nothing. Every apply is server-side
# with the field manager oss-platform; running it again changes nothing.
#
# Usage: scripts/progressive-delivery/apply-rollout-service.sh
# Exit codes: 0 applied; 1 the cluster is not the platform's, or an apply or the dry run failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

FILES=(openchoreo/cluster-agent-rbac.yaml analysis/success-rate.yaml monitoring/podmonitor.yaml)
TYPE="component-types/rollout-service.yaml"
(($# == 0)) || die "usage: apply-rollout-service.sh"
require_cmd kubectl
for f in "${FILES[@]}" "$TYPE"; do
  [[ -f "$PD_DIR/$f" ]] || die "missing $PD_DIR/$f"
done
require_cluster

apply() {
  local out
  out="$(kubectl apply --server-side --field-manager="$FIELD_MANAGER" "$@" 2>&1)" || {
    printf '%s\n' "$out" >&2
    return 1
  }
  printf '%s\n' "$out" | sed 's/^/  /' >&2
}

for f in "${FILES[@]}"; do
  apply -f "$PD_DIR/$f" || die "cannot apply platform/progressive-delivery/$f"
done
apply --dry-run=server -f "$PD_DIR/$TYPE" ||
  die "the OpenChoreo webhook rejects platform/progressive-delivery/$TYPE (server-side dry run); nothing of it was applied"
apply -f "$PD_DIR/$TYPE" || die "cannot apply platform/progressive-delivery/$TYPE"
kubectl get clustercomponenttype rollout-service >/dev/null ||
  die "ClusterComponentType rollout-service is missing after the apply"
log "rollout-service, its analysis, PodMonitor and agent role are applied"
