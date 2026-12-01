#!/usr/bin/env bash
# Create the oss-platform k3d cluster, or bring an existing one back to a healthy state
# (design D13). A [server] recipe: it runs on the server. Idempotent: on a healthy cluster it
# only reads, and it never restarts CoreDNS unless the hairpin override changed.
#
# Steps: run verify-host; refuse a node whose image digest differs from K3S_IMAGE; start a
#   stopped cluster, or sweep leftovers and create one from platform/foundation/k3d-config.yaml
#   (k3d's load balancer and tools images pinned by digest through K3D_IMAGE_LOADBALANCER and
#   K3D_IMAGE_TOOLS);
#   write the dedicated kubeconfig (mode 0600); wait for the node; repair CoreDNS's NodeHosts
#   when any entry k3d injects (host.k3d.internal, the load balancer, the server node) is
#   missing after a restart outside k3d (k3d cluster stop and start); write /etc/machine-id in the
#   node; wait for CoreDNS, the local-path provisioner and metrics-server, and until the
#   metrics API lists the node; apply the CoreDNS hairpin override when it differs.
#
# Usage: scripts/foundation/create-cluster.sh
# Environment: XDG_STATE_HOME (the kubeconfig's directory); CREATE_CLUSTER_METRICS_TIMEOUT
#   and CREATE_CLUSTER_HOSTS_TIMEOUT shorten the waits (tests only); see scripts/lib/kube.sh.
# Exit codes: 0 the cluster is up; 1 a host check failed, the node image is stale, a leftover
#   network still has containers, or a wait timed out.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

CONFIG="$ROOT/platform/foundation/k3d-config.yaml"
HAIRPIN="$ROOT/platform/foundation/coredns-custom.yaml"
METRICS_TIMEOUT="${CREATE_CLUSTER_METRICS_TIMEOUT:-120}"
HOSTS_TIMEOUT="${CREATE_CLUSTER_HOSTS_TIMEOUT:-60}"

load_versions K3S_IMAGE K3D_VERSION K3D_PROXY_IMAGE K3D_TOOLS_IMAGE
# k3d reads its helper images from these variables; otherwise it pulls them by tag.
export K3S_IMAGE K3D_IMAGE_LOADBALANCER="$K3D_PROXY_IMAGE" K3D_IMAGE_TOOLS="$K3D_TOOLS_IMAGE"

log "== host checks"
VERIFY_ROWS='' "$ROOT/scripts/foundation/verify-host.sh" >&2 ||
  die "the host checks failed; fix them, then run \`just create-cluster\` again"

# 1. Reuse, start or create
mapfile -t states < <(cluster_container_states)
if ((${#states[@]} == 0)); then
  log "== creating the $CLUSTER_NAME cluster"
  sweep_cluster_leftovers >&2 ||
    die "a leftover network $CLUSTER_NETWORK is in use; remove the containers named above, then run \`just create-cluster\`"
  k3d cluster create --config "$CONFIG" >&2
elif [[ " ${states[*]} " != *" $SERVER_NODE "* ]]; then
  die "the $CLUSTER_NAME cluster has containers but no $SERVER_NODE (${states[*]}); run \`just delete-cluster\`, then \`just create-cluster\`"
else
  node_image_matches ||
    die "the node $SERVER_NODE runs $NODE_IMAGE, but versions.env pins $K3S_IMAGE; run \`just delete-cluster\`, then \`just create-cluster\`"
  if printf '%s\n' "${states[@]}" | grep -qv ' running$'; then
    log "== starting the stopped $CLUSTER_NAME cluster"
    k3d cluster start "$CLUSTER_NAME" >&2
  else
    log "== the $CLUSTER_NAME cluster exists and runs $K3S_IMAGE"
  fi
fi

# 2. The dedicated kubeconfig, replaced only when k3d's differs
umask 077
mkdir -p "$OSS_STATE_DIR"
fresh="$(mktemp "$OSS_STATE_DIR/kubeconfig.XXXXXX")"
trap 'rm -f "$fresh"' EXIT
k3d kubeconfig get "$CLUSTER_NAME" >"$fresh"
if [[ -f "$KUBECONFIG_FILE" ]] && cmp -s "$fresh" "$KUBECONFIG_FILE"; then
  rm -f "$fresh"
else
  chmod 600 "$fresh"
  mv -f "$fresh" "$KUBECONFIG_FILE"
fi
chmod 600 "$KUBECONFIG_FILE"
[[ "$(kubectl config current-context 2>/dev/null)" == "$KUBE_CONTEXT" ]] ||
  kubectl config use-context "$KUBE_CONTEXT" >/dev/null

wait_for_node() {
  kubectl wait --for=condition=Ready node --all --timeout="${KUBE_WAIT_TIMEOUT}s" >/dev/null ||
    die "the node did not become Ready within ${KUBE_WAIT_TIMEOUT}s"
}

# The NodeHosts entries k3d injects. After a restart outside k3d, k3s restores only the node's
# own line (after about six minutes), so the server node alone does not prove the repair.
NODE_HOSTS=(host.k3d.internal "$LB_NODE" "$SERVER_NODE")

# node_hosts_missing: print the k3d entries that CoreDNS's NodeHosts lacks, one per line
node_hosts_missing() {
  local hosts name
  hosts="$(kubectl -n kube-system get configmap coredns -o 'go-template={{index .data "NodeHosts"}}' 2>/dev/null || true)"
  for name in "${NODE_HOSTS[@]}"; do
    awk -v name="$name" '{ for (i = 2; i <= NF; i++) if ($i == name) found = 1 } END { exit !found }' <<<"$hosts" ||
      printf '%s\n' "$name"
  done
}

# node_hosts_ok [seconds]: NodeHosts lists every k3d entry within the time given; otherwise
# MISSING_HOSTS names the entries still missing
node_hosts_ok() {
  local deadline=$((SECONDS + ${1:-0}))
  while :; do
    MISSING_HOSTS="$(node_hosts_missing | paste -sd' ' -)"
    [[ -z "$MISSING_HOSTS" ]] && return 0
    ((SECONDS < deadline)) || return 1
    sleep "$KUBE_POLL_INTERVAL"
  done
}

# 3. Node, CoreDNS host entries and machine ID
wait_for_node
if ! node_hosts_ok "$HOSTS_TIMEOUT"; then
  log "== CoreDNS's NodeHosts lacks $MISSING_HOSTS (the node restarted outside k3d); restarting the cluster through k3d to restore the entries"
  k3d cluster stop "$CLUSTER_NAME" >&2
  k3d cluster start "$CLUSTER_NAME" >&2
  wait_for_node
  node_hosts_ok "$HOSTS_TIMEOUT" ||
    die "CoreDNS's NodeHosts still lacks $MISSING_HOSTS after a k3d restart; run \`just delete-cluster\`, then \`just create-cluster\`"
fi
docker exec "$SERVER_NODE" sh -c '[ -s /etc/machine-id ] || cat /proc/sys/kernel/random/uuid | tr -d - > /etc/machine-id'

# 4. Add-ons and the metrics API
wait_for_deployments kube-system coredns local-path-provisioner metrics-server
started=$SECONDS
until kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes 2>/dev/null | grep -qF "\"name\":\"$SERVER_NODE\""; do
  ((SECONDS - started < METRICS_TIMEOUT)) ||
    die "the metrics API did not list $SERVER_NODE within ${METRICS_TIMEOUT}s after metrics-server became Available; see kubectl -n kube-system logs deploy/metrics-server"
  sleep "$KUBE_POLL_INTERVAL"
done
log "== the metrics API listed the node $((SECONDS - started))s after metrics-server became Available"

# 5. The hairpin override, applied and rolled out only when it changed
status=0
kubectl diff -f "$HAIRPIN" >/dev/null 2>&1 || status=$?
case "$status" in
  0) log "== the CoreDNS hairpin override is up to date" ;;
  1)
    log "== applying the CoreDNS hairpin override"
    kubectl apply --field-manager=oss-platform -f "$HAIRPIN" >&2
    kubectl -n kube-system rollout restart deployment/coredns >&2
    kubectl -n kube-system rollout status deployment/coredns --timeout="${KUBE_WAIT_TIMEOUT}s" >&2
    ;;
  *) die "kubectl diff failed for $HAIRPIN (exit status $status)" ;;
esac

# 6. Where to go next
printf 'Cluster   %s (context %s)\n' "$CLUSTER_NAME" "$KUBE_CONTEXT"
printf 'API       %s\n' "$(kubectl config view --minify -o 'jsonpath={.clusters[0].cluster.server}')"
printf 'Kubeconfig %s (on the server only)\n' "$KUBECONFIG_FILE"
printf '\nPorts (just show-ports)\n'
"$ROOT/scripts/foundation/show-ports.sh" | sed 's/^/  /'
printf '\nNext: just verify-foundation checks the layer; just run-kubectl runs kubectl here from the workstation.\n'
