#!/usr/bin/env bats
# Tests for scripts/foundation/create-cluster.sh, run from a scratch checkout with a stub
# verify-host and fake docker, k3d and kubectl. FAKE_CLUSTER picks the Docker state: none,
# running or stopped; FAKE_NETWORK=1 adds a leftover k3d-oss-platform network; FAKE_NODE_HOSTS
# replaces CoreDNS's NodeHosts until a k3d start (always, with FAKE_NODE_HOSTS_STUCK=1).

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/scripts/foundation" "$CO/platform"
  cp "$REPO_ROOT"/scripts/lib/{common,kube,ports}.sh "$CO/scripts/lib/"
  cp "$REPO_ROOT"/scripts/foundation/{create-cluster,show-ports}.sh "$CO/scripts/foundation/"
  cp -R "$REPO_ROOT/platform/foundation" "$CO/platform/"
  cp "$REPO_ROOT/versions.env" "$CO/"
  printf '#!/usr/bin/env bash\necho verify-host >>"$CALLS"\n[[ -z "${VERIFY_ROWS:-}" ]] || echo nested >>"$VERIFY_ROWS"\nexit "${FAKE_VERIFY_HOST_STATUS:-0}"\n' >"$CO/scripts/foundation/verify-host.sh"
  chmod +x "$CO/scripts/foundation/verify-host.sh"
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  load_versions K3S_IMAGE K3D_PROXY_IMAGE K3D_TOOLS_IMAGE
  DIGEST="sha256:${K3S_IMAGE##*@sha256:}"
  export DIGEST

  fake docker 'case "$*" in
  "ps -a --filter label=k3d.cluster=oss-platform --format {{.Names}} {{.State}}")
    case "${FAKE_CLUSTER:-none}" in
      running) printf "k3d-oss-platform-serverlb running\nk3d-oss-platform-server-0 running\n" ;;
      stopped) printf "k3d-oss-platform-serverlb exited\nk3d-oss-platform-server-0 exited\n" ;;
    esac ;;
  "inspect -f {{.Config.Image}} {{.Image}} k3d-oss-platform-server-0")
    printf "docker.io/rancher/k3s:v1.36.6-k3s1@x %s\n" "${FAKE_NODE_IMAGE:-$DIGEST}" ;;
  "image inspect -f {{join .RepoDigests \" \"}} "*) printf "%s\n" "${FAKE_REPO_DIGESTS:-}" ;;
  "network ls --filter name=^k3d-oss-platform\$ --filter label=app=k3d --format {{.Name}}")
    [[ -z "${FAKE_NETWORK:-}" ]] || echo k3d-oss-platform ;;
  "network inspect "*) printf "%s\n" "${FAKE_ATTACHED:-}" ;;
  "volume ls "*) ;;
esac
exit 0'
  fake k3d 'case "$*" in
  "kubeconfig get oss-platform")
    printf "apiVersion: v1\nclusters:\n- cluster:\n    server: https://127.0.0.1:6550\n  name: k3d-oss-platform\ncurrent-context: k3d-oss-platform\nkind: Config\n" ;;
  "cluster create "* | "cluster start "*)
    echo "k3d ${1} ${2} K3S_IMAGE=$K3S_IMAGE LB=${K3D_IMAGE_LOADBALANCER:-} TOOLS=${K3D_IMAGE_TOOLS:-}" >>"$BATS_TEST_TMPDIR/k3d-env.log" ;;
esac
exit 0'
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "config view --minify -o jsonpath={.clusters[0].cluster.server}") echo https://127.0.0.1:6550 ;;
  "get --raw /apis/metrics.k8s.io/v1beta1/nodes")
    [[ -n "${FAKE_NO_METRICS:-}" ]] || echo "{\"items\":[{\"metadata\":{\"name\":\"k3d-oss-platform-server-0\"}}]}" ;;
  "-n kube-system get configmap coredns -o go-template="*)
    if [[ -n "${FAKE_NODE_HOSTS+set}" ]] && { [[ -n "${FAKE_NODE_HOSTS_STUCK:-}" ]] || ! grep -q "^k3d cluster start" "$CALLS"; }; then
      printf "%b" "$FAKE_NODE_HOSTS"
    else
      printf "172.19.0.1 host.k3d.internal\n172.19.0.3 k3d-oss-platform-serverlb\n172.19.0.2 k3d-oss-platform-server-0\n"
    fi ;;
  "diff -f "*) exit "${FAKE_DIFF_STATUS:-0}" ;;
esac
exit 0'
}

create_cluster() {
  "$CO/scripts/foundation/create-cluster.sh"
}

@test "with no cluster it sweeps, then creates the cluster from the config with K3S_IMAGE" {
  run create_cluster
  [ "$status" -eq 0 ]
  grep -qx "k3d cluster create --config $CO/platform/foundation/k3d-config.yaml" "$CALLS"
  [ "$(cat "$BATS_TEST_TMPDIR/k3d-env.log")" = "k3d cluster create K3S_IMAGE=$K3S_IMAGE LB=$K3D_PROXY_IMAGE TOOLS=$K3D_TOOLS_IMAGE" ]
  [[ "$output" == *"Cluster   oss-platform (context k3d-oss-platform)"* ]]
  [[ "$output" == *"API       https://127.0.0.1:6550"* ]]
}

@test "the host checks run first, and a failing one stops the recipe" {
  FAKE_VERIFY_HOST_STATUS=1 run create_cluster
  [ "$status" -ne 0 ]
  [[ "$output" == *"the host checks failed"* ]]
  [ "$(head -n1 "$CALLS")" = "verify-host" ]
  run ! grep -q '^k3d' "$CALLS"
}

@test "the host checks write no verification rows" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  run create_cluster
  [ "$status" -eq 0 ]
  [ ! -e "$VERIFY_ROWS" ]
}

@test "a node image with another digest fails, names both images and never creates" {
  export FAKE_CLUSTER=running FAKE_NODE_IMAGE=sha256:0000000000000000000000000000000000000000000000000000000000000000
  run create_cluster
  [ "$status" -ne 0 ]
  [[ "$output" == *"runs docker.io/rancher/k3s:v1.36.6-k3s1@x (sha256:0000000000000000000000000000000000000000000000000000000000000000), but versions.env pins $K3S_IMAGE; run \`just delete-cluster\`"* ]]
  run ! grep -qE '^k3d cluster (create|start|stop)' "$CALLS"
}

@test "a node image whose digest matches by .Image leads to no create call" {
  export FAKE_CLUSTER=running
  run create_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"exists and runs"* ]]
  run ! grep -qE '^k3d cluster (create|start|stop)' "$CALLS"
}

@test "a node image whose digest matches only by RepoDigests leads to no create call" {
  export FAKE_CLUSTER=running FAKE_NODE_IMAGE=sha256:1111111111111111111111111111111111111111111111111111111111111111
  export FAKE_REPO_DIGESTS="rancher/k3s@$DIGEST"
  run create_cluster
  [ "$status" -eq 0 ]
  run ! grep -qE '^k3d cluster (create|start|stop)' "$CALLS"
}

@test "a stopped cluster is started, not created" {
  export FAKE_CLUSTER=stopped
  run create_cluster
  [ "$status" -eq 0 ]
  [ "$(grep -E '^k3d cluster' "$CALLS")" = "k3d cluster start oss-platform" ]
}

@test "k3d gets its load balancer and tools images from versions.env, pinned by digest" {
  export FAKE_CLUSTER=stopped K3D_IMAGE_LOADBALANCER=ghcr.io/k3d-io/k3d-proxy:latest
  run create_cluster
  [ "$status" -eq 0 ]
  [[ "$K3D_PROXY_IMAGE" == ghcr.io/k3d-io/k3d-proxy:*@sha256:* && "$K3D_TOOLS_IMAGE" == ghcr.io/k3d-io/k3d-tools:*@sha256:* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/k3d-env.log")" = "k3d cluster start K3S_IMAGE=$K3S_IMAGE LB=$K3D_PROXY_IMAGE TOOLS=$K3D_TOOLS_IMAGE" ]
}

@test "a leftover network with no containers is removed before the create" {
  export FAKE_NETWORK=1
  run create_cluster
  [ "$status" -eq 0 ]
  run grep -nE '^(docker network rm|k3d cluster create)' "$CALLS"
  [[ "${lines[0]}" == *"docker network rm k3d-oss-platform" ]]
  [[ "${lines[1]}" == *"k3d cluster create --config"* ]]
}

@test "a leftover network with containers attached stops the create and names them" {
  export FAKE_NETWORK=1 FAKE_ATTACHED="stray-1 stray-2"
  run create_cluster
  [ "$status" -ne 0 ]
  [[ "$output" == *"network k3d-oss-platform still has containers attached: stray-1 stray-2"* ]]
  run ! grep -qE '^(docker network rm|k3d cluster create)' "$CALLS"
}

@test "the kubeconfig is written with mode 0600 and the right context" {
  run create_cluster
  [ "$status" -eq 0 ]
  kubeconfig="$XDG_STATE_HOME/oss-platform/kubeconfig"
  [ "$(stat -c %a "$kubeconfig")" = 600 ]
  grep -q 'current-context: k3d-oss-platform' "$kubeconfig"
  [ "$(find "$XDG_STATE_HOME/oss-platform" -name 'kubeconfig.*' | wc -l)" -eq 0 ]
  [ ! -e "$HOME/.kube/config" ]
}

@test "the machine ID is written only when missing" {
  run create_cluster
  [ "$status" -eq 0 ]
  grep -qF "docker exec k3d-oss-platform-server-0 sh -c [ -s /etc/machine-id ] || cat /proc/sys/kernel/random/uuid | tr -d - > /etc/machine-id" "$CALLS"
}

@test "the metrics poll gives up after its timeout with a clear message" {
  export FAKE_NO_METRICS=1 CREATE_CLUSTER_METRICS_TIMEOUT=1 KUBE_POLL_INTERVAL=0.2
  run create_cluster
  [ "$status" -ne 0 ]
  [[ "$output" == *"the metrics API did not list k3d-oss-platform-server-0 within 1s after metrics-server became Available"* ]]
}

@test "the metrics timeout defaults to 120 s" {
  grep -q 'METRICS_TIMEOUT="${CREATE_CLUSTER_METRICS_TIMEOUT:-120}"' "$REPO_ROOT/scripts/foundation/create-cluster.sh"
}

@test "missing NodeHosts entries are restored by a k3d stop and start" {
  export FAKE_CLUSTER=running FAKE_NODE_HOSTS="" CREATE_CLUSTER_HOSTS_TIMEOUT=0
  run create_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"CoreDNS's NodeHosts lacks host.k3d.internal k3d-oss-platform-serverlb k3d-oss-platform-server-0"* ]]
  [ "$(grep -E '^k3d cluster' "$CALLS")" = "$(printf 'k3d cluster stop oss-platform\nk3d cluster start oss-platform')" ]
}

@test "NodeHosts with only the node's own line, as k3s restores it, still gets the k3d restart" {
  export FAKE_CLUSTER=running FAKE_NODE_HOSTS="172.19.0.2 k3d-oss-platform-server-0\n" CREATE_CLUSTER_HOSTS_TIMEOUT=0
  run create_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"CoreDNS's NodeHosts lacks host.k3d.internal k3d-oss-platform-serverlb (the node restarted outside k3d)"* ]]
  [ "$(grep -E '^k3d cluster' "$CALLS")" = "$(printf 'k3d cluster stop oss-platform\nk3d cluster start oss-platform')" ]
}

@test "NodeHosts that a k3d restart does not repair fails and names the missing entries" {
  export FAKE_CLUSTER=running FAKE_NODE_HOSTS="172.19.0.2 k3d-oss-platform-server-0\n" FAKE_NODE_HOSTS_STUCK=1
  export CREATE_CLUSTER_HOSTS_TIMEOUT=0
  run create_cluster
  [ "$status" -ne 0 ]
  [[ "$output" == *"CoreDNS's NodeHosts still lacks host.k3d.internal k3d-oss-platform-serverlb after a k3d restart"* ]]
}

@test "a similar name does not count as a NodeHosts entry" {
  export FAKE_CLUSTER=running CREATE_CLUSTER_HOSTS_TIMEOUT=0
  export FAKE_NODE_HOSTS="172.19.0.1 host.k3d.internal.example\n172.19.0.3 k3d-oss-platform-serverlb\n172.19.0.2 k3d-oss-platform-server-0\n"
  run create_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"CoreDNS's NodeHosts lacks host.k3d.internal (the node restarted outside k3d)"* ]]
}

@test "an unchanged hairpin override restarts nothing; a changed one is applied and rolled out" {
  export FAKE_CLUSTER=running
  run create_cluster
  [ "$status" -eq 0 ]
  run ! grep -qE '^kubectl (apply|-n kube-system rollout)' "$CALLS"

  : >"$CALLS"
  FAKE_DIFF_STATUS=1 run create_cluster
  [ "$status" -eq 0 ]
  grep -qx "kubectl apply --field-manager=oss-platform -f $CO/platform/foundation/coredns-custom.yaml" "$CALLS"
  grep -qx 'kubectl -n kube-system rollout restart deployment/coredns' "$CALLS"
}

@test "every kubectl call targets the dedicated kubeconfig" {
  export KUBECONFIG=/elsewhere HELM_KUBECONTEXT=other
  run create_cluster
  [ "$status" -eq 0 ]
  run grep -v "KUBECONFIG=$XDG_STATE_HOME/oss-platform/kubeconfig HELM_KUBECONTEXT=k3d-oss-platform\$" "$KUBE_ENV_LOG"
  [ -z "$output" ]
}
