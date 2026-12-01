# shellcheck shell=bash
# Helpers for scripts that talk to the platform cluster (design D5, D8, D11). Source it after
# common.sh, and only from scripts that use the cluster: sourcing it points KUBECONFIG and
# HELM_KUBECONTEXT at the platform cluster, whatever the caller exported, so a recipe can never
# act on another cluster. It sets no shell options.
#
#   CLUSTER_NAME, KUBE_CONTEXT       oss-platform, k3d-oss-platform
#   SERVER_NODE, LB_NODE             the k3d server and load balancer containers (and node name)
#   CLUSTER_NETWORK                  the cluster's Docker network, k3d-oss-platform
#   OSS_STATE_DIR                    ${XDG_STATE_HOME:-~/.local/state}/oss-platform
#   KUBECONFIG_FILE                  the dedicated kubeconfig in OSS_STATE_DIR
#   KUBE_WAIT_TIMEOUT                seconds the waits allow (default 180)
#   KUBE_POLL_INTERVAL               seconds between polls (default 2; tests set 0)
#
#   require_cluster                  die with "run `just create-cluster`" unless the kubeconfig
#                                    exists, its context is k3d-oss-platform, the API answers
#                                    /readyz with ok, and the only node is SERVER_NODE
#   wait_for_deployments <ns> <name>…
#                                    poll until the Deployments exist, then wait until they are
#                                    Available, all within KUBE_WAIT_TIMEOUT

# shellcheck disable=SC2034 # the constants are used by the scripts that source this file
{
  CLUSTER_NAME=oss-platform
  KUBE_CONTEXT="k3d-$CLUSTER_NAME"
  SERVER_NODE="k3d-$CLUSTER_NAME-server-0"
  LB_NODE="k3d-$CLUSTER_NAME-serverlb"
  CLUSTER_NETWORK="k3d-$CLUSTER_NAME"
  OSS_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/oss-platform"
  KUBECONFIG_FILE="$OSS_STATE_DIR/kubeconfig"
  KUBE_WAIT_TIMEOUT="${KUBE_WAIT_TIMEOUT:-180}"
  KUBE_POLL_INTERVAL="${KUBE_POLL_INTERVAL:-2}"
}
export KUBECONFIG="$KUBECONFIG_FILE" HELM_KUBECONTEXT="$KUBE_CONTEXT"

require_cluster() {
  local hint="run \`just create-cluster\`" context ready nodes
  [[ -f "$KUBECONFIG_FILE" ]] ||
    die "no kubeconfig at $KUBECONFIG_FILE, so the $CLUSTER_NAME cluster does not exist here; $hint"
  context="$(kubectl config current-context 2>/dev/null)" || context=""
  [[ "$context" == "$KUBE_CONTEXT" ]] ||
    die "the current context of $KUBECONFIG_FILE is '$context', not $KUBE_CONTEXT; $hint"
  ready="$(kubectl get --raw /readyz --request-timeout=10s 2>/dev/null)" || ready=""
  [[ "$ready" == ok ]] ||
    die "the Kubernetes API of the $CLUSTER_NAME cluster is not ready; $hint"
  nodes="$(kubectl get nodes -o name --request-timeout=10s 2>/dev/null)" || nodes=""
  [[ "$nodes" == "node/$SERVER_NODE" ]] ||
    die "the cluster behind $KUBECONFIG_FILE is not $CLUSTER_NAME (nodes: ${nodes//$'\n'/ }); $hint"
}

wait_for_deployments() {
  local ns=$1 name left deadline=$((SECONDS + KUBE_WAIT_TIMEOUT)) targets=()
  shift
  for name in "$@"; do
    until kubectl -n "$ns" get deployment "$name" >/dev/null 2>&1; do
      ((SECONDS < deadline)) || die "deployment $ns/$name did not appear within ${KUBE_WAIT_TIMEOUT}s"
      sleep "$KUBE_POLL_INTERVAL"
    done
    targets+=("deployment/$name")
  done
  left=$((deadline - SECONDS))
  ((left > 0)) || left=1
  kubectl -n "$ns" wait --for=condition=Available --timeout="${left}s" "${targets[@]}" >/dev/null ||
    die "deployments in $ns did not become Available within ${KUBE_WAIT_TIMEOUT}s: ${targets[*]}"
}
