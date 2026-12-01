#!/usr/bin/env bats
# Tests for scripts/lib/kube.sh. Each case runs a small driver script that sources the
# libraries, so `die` ends the driver rather than the test.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  STATE="$XDG_STATE_HOME/oss-platform"
  mkdir -p "$STATE"
  printf 'apiVersion: v1\nkind: Config\n' >"$STATE/kubeconfig"
  fake kubectl
  fake helm
}

# drive <bash source>: run the source after sourcing common.sh and kube.sh
drive() {
  local body=$1
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/lib/common.sh"
source "$REPO_ROOT/scripts/lib/kube.sh"
'"$body"
}

@test "the caller's KUBECONFIG and HELM_KUBECONTEXT never reach kubectl or helm" {
  export KUBECONFIG=/elsewhere/config HELM_KUBECONTEXT=some-other-cluster
  run drive 'kubectl get pods; helm list; require_cluster'
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$KUBE_ENV_LOG")" -ge 5 ]
  run grep -v "KUBECONFIG=$STATE/kubeconfig HELM_KUBECONTEXT=k3d-oss-platform\$" "$KUBE_ENV_LOG"
  [ -z "$output" ]
}

@test "the constants name the oss-platform cluster" {
  run drive 'printf "%s\n" "$CLUSTER_NAME" "$KUBE_CONTEXT" "$SERVER_NODE" "$LB_NODE" "$CLUSTER_NETWORK" "$KUBECONFIG_FILE"'
  [ "$output" = "$(printf 'oss-platform\nk3d-oss-platform\nk3d-oss-platform-server-0\nk3d-oss-platform-serverlb\nk3d-oss-platform\n%s' "$STATE/kubeconfig")" ]
}

@test "XDG_STATE_HOME moves the state directory" {
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  run drive 'printf "%s\n" "$KUBECONFIG"'
  [ "$output" = "$BATS_TEST_TMPDIR/state/oss-platform/kubeconfig" ]
}

@test "sourcing common.sh alone leaves KUBECONFIG untouched" {
  export KUBECONFIG=/elsewhere/config
  run bash -c 'source "$REPO_ROOT/scripts/lib/common.sh"; printf "%s|%s" "$KUBECONFIG" "${HELM_KUBECONTEXT:-unset}"'
  [ "$output" = "/elsewhere/config|unset" ]
}

@test "require_cluster passes against the oss-platform cluster" {
  run drive 'require_cluster; echo guarded'
  [ "$status" -eq 0 ]
  [ "$output" = guarded ]
}

# refused <reason fragment>: the guard failed with the hint and nothing was applied
refused() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"$1"* ]]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -qE '^kubectl (apply|create|delete|patch|replace)' "$CALLS"
}

@test "require_cluster stops before any change when the kubeconfig is missing" {
  rm "$STATE/kubeconfig"
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "no kubeconfig at $STATE/kubeconfig"
}

@test "require_cluster stops before any change on a wrong context" {
  export FAKE_KUBE_CONTEXT=kind-lab
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "is 'kind-lab', not k3d-oss-platform"
}

@test "require_cluster stops before any change when the API is not ready" {
  export FAKE_KUBE_READYZ="[-]etcd failed"
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "the Kubernetes API of the oss-platform cluster is not ready"
}

@test "require_cluster stops before any change on a wrong node name" {
  export FAKE_KUBE_NODE=kind-control-plane
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "is not oss-platform (nodes: node/kind-control-plane)"
}

@test "wait_for_deployments polls until the Deployments exist, then waits for Available" {
  fake kubectl 'case "$*" in
  "-n kube-system get deployment coredns")
    n=$(cat "$BATS_TEST_TMPDIR/polls" 2>/dev/null || echo 0)
    echo $((n + 1)) >"$BATS_TEST_TMPDIR/polls"
    ((n >= 2)) || exit 1 ;;
esac
exit 0'
  run drive 'wait_for_deployments kube-system coredns metrics-server'
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/polls")" -eq 3 ]
  [ "$(grep -c 'get deployment coredns' "$CALLS")" -eq 3 ]
  grep -qE '^kubectl -n kube-system wait --for=condition=Available --timeout=[0-9]+s deployment/coredns deployment/metrics-server$' "$CALLS"
}

@test "wait_for_deployments gives up when a Deployment never appears" {
  export KUBE_WAIT_TIMEOUT=1 KUBE_POLL_INTERVAL=0.2
  fake kubectl 'exit 1'
  run drive 'wait_for_deployments kube-system nonesuch'
  [ "$status" -ne 0 ]
  [[ "$output" == *"deployment kube-system/nonesuch did not appear within 1s"* ]]
  run ! grep -q ' wait ' "$CALLS"
}
