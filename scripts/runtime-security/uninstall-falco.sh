#!/usr/bin/env bash
# Remove the runtime-security layer (design D13 of add-runtime-security): the Helm release, then
# the falco-system namespace with everything left in it (the NetworkPolicy), and a leftover
# falco-test namespace of an interrupted test. The chart and rules caches under
# ~/.cache/oss-platform/ stay; they are safe to delete.
#
# Usage: scripts/runtime-security/uninstall-falco.sh
# Exit codes: 0 removed (also when nothing was installed); 1 a step failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

(($# == 0)) || die 2 "usage: uninstall-falco.sh"
require_cmd helm kubectl
require_cluster

if helm status "$RS_RELEASE" --namespace "$RS_NS" >/dev/null 2>&1; then
  log "==> helm uninstall $RS_RELEASE"
  helm uninstall "$RS_RELEASE" --namespace "$RS_NS" --wait --timeout 300s >/dev/null ||
    die "helm uninstall of release $RS_RELEASE failed"
else
  log "==> no release $RS_RELEASE in $RS_NS"
fi
for ns in falco-test "$RS_NS"; do
  if kubectl get namespace "$ns" >/dev/null 2>&1; then
    log "==> namespace $ns"
    kubectl delete namespace "$ns" --wait --timeout=180s >/dev/null || die "cannot delete namespace $ns"
  fi
done
log "the runtime-security layer is removed"
