#!/usr/bin/env bash
# Delete the canary drill's project (design D12 of add-progressive-delivery): the component's
# ReleaseBindings, its Workload and Component, the ProjectReleaseBindings and the Project, then wait
# until both cell namespaces are gone. The committed release record under releases/ stays.
#
# Usage: scripts/progressive-delivery/delete-drill.sh
# Environment: PD_DRILL_TIMEOUT (seconds to wait for the namespaces, default 240)
# Exit codes: 0 deleted; 1 a delete failed or a namespace stayed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

TIMEOUT="${PD_DRILL_TIMEOUT:-240}"
(($# == 0)) || die "usage: delete-drill.sh"
require_cmd kubectl jq
require_cluster

bindings="$(kubectl -n default get releasebindings -o json |
  jq -r '.items[] | select(.spec.owner.componentName == "rollout-drill" and .spec.owner.projectName == "rollout-drill") | .metadata.name')" ||
  die "cannot list the ReleaseBindings in default"
for b in $bindings; do
  kubectl -n default delete releasebinding "$b" --ignore-not-found --wait=false >/dev/null || die "cannot delete ReleaseBinding $b"
done
kubectl -n default delete workload rollout-drill --ignore-not-found >/dev/null || die "cannot delete Workload rollout-drill"
kubectl -n default delete component rollout-drill --ignore-not-found >/dev/null || die "cannot delete Component rollout-drill"
kubectl -n default delete projectreleasebinding rollout-drill-development rollout-drill-production --ignore-not-found >/dev/null ||
  die "cannot delete the drill's ProjectReleaseBindings"
kubectl -n default delete project rollout-drill --ignore-not-found >/dev/null || die "cannot delete Project rollout-drill"

deadline=$((SECONDS + TIMEOUT))
while [[ -n "$(kubectl get namespaces -l openchoreo.dev/project=rollout-drill -o name 2>/dev/null)" ]]; do
  ((SECONDS < deadline)) ||
    die "the drill's cell namespaces are still there after ${TIMEOUT}s: $(kubectl get namespaces -l openchoreo.dev/project=rollout-drill -o name | tr '\n' ' ')"
  sleep "$KUBE_POLL_INTERVAL"
done
log "the drill project is deleted; releases/default/rollout-drill/ is kept"
