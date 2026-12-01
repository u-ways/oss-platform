#!/usr/bin/env bash
# Delete the probe workload: its namespace and everything in it. A [server] recipe: it runs on
# the server. A missing namespace is not an error.
#
# Usage: scripts/foundation/delete-probe.sh
# Exit codes: 0 the namespace is gone; 1 the cluster is missing or the deletion timed out.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

PROBE_NAMESPACE=oss-platform-probe

require_cluster
kubectl delete namespace "$PROBE_NAMESPACE" --ignore-not-found --wait=true --timeout="${KUBE_WAIT_TIMEOUT}s" >&2
log "the probe namespace $PROBE_NAMESPACE is gone"
