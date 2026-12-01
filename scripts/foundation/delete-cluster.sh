#!/usr/bin/env bash
# Delete the oss-platform cluster and whatever an interrupted create left behind, then prove
# that nothing of it remains (design D13). A [server] recipe: it runs on the server.
#
# It touches only containers and volumes labelled k3d.cluster=oss-platform, the network named
# exactly k3d-oss-platform that carries app=k3d (never while a container is attached to it),
# and the dedicated kubeconfig. k3d's kubeconfig clean-up follows KUBECONFIG, which kube.sh
# points at the dedicated kubeconfig, so ~/.kube/config is never edited.
#
# Usage: scripts/foundation/delete-cluster.sh
# Output: what was removed, then one PASS or FAIL line per proof and a summary.
# Exit codes: 0 nothing of the cluster remains (also when there was nothing to delete);
#   1 something remains, for example a network that still has containers attached.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

ports_load || die "the port registry is malformed (see above)"

mapfile -t states < <(cluster_container_states)
mapfile -t volumes < <(cluster_volumes)
network="$(cluster_network)"
if ((${#states[@]} + ${#volumes[@]} == 0)) && [[ -z "$network" && ! -e "$KUBECONFIG_FILE" ]]; then
  log "nothing to delete: there is no $CLUSTER_NAME cluster, network, volume or kubeconfig"
fi

if ((${#states[@]} > 0)); then
  log "== deleting the $CLUSTER_NAME cluster"
  k3d cluster delete "$CLUSTER_NAME" >&2
fi

# Sweep what k3d left (a network from an interrupted create, stray containers or volumes); a
# network that is still in use stays, and the network proof below names its containers.
sweep_cluster_leftovers >&2 || true

no_containers() {
  local left
  left="$(cluster_container_states | cut -d' ' -f1 | paste -sd' ' -)"
  [[ -z "$left" ]] || {
    printf 'containers labelled k3d.cluster=%s remain: %s\n' "$CLUSTER_NAME" "$left"
    return 1
  }
}

no_volumes() {
  local left
  left="$(cluster_volumes | paste -sd' ' -)"
  [[ -z "$left" ]] || {
    printf 'volumes labelled k3d.cluster=%s remain: %s\n' "$CLUSTER_NAME" "$left"
    return 1
  }
}

no_network() {
  local attached
  [[ -z "$(cluster_network)" ]] && return 0
  attached="$(network_attached | paste -sd' ' -)"
  printf 'the network %s remains, with containers attached: %s\n' "$CLUSTER_NETWORK" "${attached:-none}"
  return 1
}

no_listeners() {
  local open=() port left=()
  mapfile -t open < <(ss -ltnH 2>/dev/null | awk '{ n = split($4, a, ":"); print a[n] }' | sort -u)
  while IFS= read -r port; do
    [[ " ${open[*]} " == *" $port "* ]] && left+=("$port")
  done < <(ports_rows | cut -f2)
  ((${#left[@]} == 0)) || {
    printf 'registry ports still listening: %s\n' "${left[*]}"
    return 1
  }
}

no_kubeconfig() {
  rm -f "$KUBECONFIG_FILE"
  [[ ! -e "$KUBECONFIG_FILE" ]] || {
    printf 'cannot remove %s\n' "$KUBECONFIG_FILE"
    return 1
  }
}

check containers no_containers
check volumes no_volumes
check network no_network
check listeners no_listeners
check kubeconfig no_kubeconfig
report_exit
