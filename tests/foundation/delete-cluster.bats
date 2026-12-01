#!/usr/bin/env bats
# Tests for scripts/foundation/delete-cluster.sh. Fake docker and k3d keep their state in
# files under $D (containers, volumes, networks, attached), so a deletion is visible to the
# proofs that follow it.

load ../helpers

setup() {
  common_setup
  D="$BATS_TEST_TMPDIR/docker"
  mkdir -p "$D"
  export D
  fake docker 'case "$*" in
  "ps -a --filter label=k3d.cluster=oss-platform --format {{.Names}} {{.State}}") cat "$D/containers" 2>/dev/null ;;
  "volume ls -q --filter label=k3d.cluster=oss-platform") cat "$D/volumes" 2>/dev/null ;;
  "network ls --filter name=^k3d-oss-platform\$ --filter label=app=k3d --format {{.Name}}") cat "$D/networks" 2>/dev/null ;;
  "network inspect -f "*) cat "$D/attached" 2>/dev/null ;;
  "rm -f "*) : >"$D/containers" ;;
  "volume rm "*) : >"$D/volumes" ;;
  "network rm "*) grep -vx -- "${*: -1}" "$D/networks" >"$D/left" || true; mv "$D/left" "$D/networks" ;;
esac
exit 0'
  fake k3d 'echo "k3d KUBECONFIG=$KUBECONFIG" >>"$BATS_TEST_TMPDIR/k3d-env.log"
if [[ "$*" == "cluster delete oss-platform" ]]; then
  : >"$D/containers"
  : >"$D/volumes"
  [[ -n "${FAKE_K3D_KEEPS_NETWORK:-}" ]] || grep -vx k3d-oss-platform "$D/networks" >"$D/left" 2>/dev/null || true
  [[ -n "${FAKE_K3D_KEEPS_NETWORK:-}" ]] || mv "$D/left" "$D/networks" 2>/dev/null || true
fi'
  fake ss
  KUBECONFIG_FILE="$XDG_STATE_HOME/oss-platform/kubeconfig"
}

# a_cluster: the Docker objects and kubeconfig of a running cluster
a_cluster() {
  printf 'k3d-oss-platform-serverlb running\nk3d-oss-platform-server-0 running\n' >"$D/containers"
  printf 'k3d-oss-platform-images\n' >"$D/volumes"
  printf 'k3d-oss-platform\n' >"$D/networks"
  mkdir -p "$(dirname "$KUBECONFIG_FILE")"
  printf 'apiVersion: v1\n' >"$KUBECONFIG_FILE"
}

delete_cluster() {
  "$REPO_ROOT/scripts/foundation/delete-cluster.sh"
}

@test "a missing cluster exits 0 and says there was nothing to delete" {
  run delete_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing to delete"* ]]
  [[ "$output" == *"5 passed, 0 failed"* ]]
  run ! grep -qE '^(k3d cluster delete|docker (rm|volume rm|network rm))' "$CALLS"
}

@test "an existing cluster is deleted with k3d, and the kubeconfig goes" {
  a_cluster
  run delete_cluster
  [ "$status" -eq 0 ]
  grep -qx 'k3d cluster delete oss-platform' "$CALLS"
  [ ! -e "$KUBECONFIG_FILE" ]
  [[ "$output" == *"PASS containers"*"PASS volumes"*"PASS network"*"PASS listeners"*"PASS kubeconfig"* ]]
}

@test "k3d's kubeconfig clean-up is pointed at the dedicated kubeconfig, never ~/.kube/config" {
  a_cluster
  export KUBECONFIG="$HOME/.kube/config"
  run delete_cluster
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/k3d-env.log")" = "k3d KUBECONFIG=$KUBECONFIG_FILE" ]
}

@test "listings carry the label filters, the network the exact name, and nothing else is removed" {
  a_cluster
  export FAKE_K3D_KEEPS_NETWORK=1
  printf 'k3d-oss-platform-serverlb exited\n' >>"$D/containers"
  fake k3d ': # k3d leaves everything behind'
  run delete_cluster
  [ "$status" -eq 0 ]
  run grep -E '^docker (ps|volume ls|network ls)' "$CALLS"
  for line in "${lines[@]}"; do
    [[ "$line" == *"--filter label=k3d.cluster=oss-platform"* || "$line" == *"--filter name=^k3d-oss-platform\$ --filter label=app=k3d"* ]]
  done
  run grep -E '^docker (rm|volume rm|network rm|rmi|system|container prune|image)' "$CALLS"
  [ "${lines[0]}" = "docker rm -f k3d-oss-platform-serverlb k3d-oss-platform-server-0 k3d-oss-platform-serverlb" ]
  [ "${lines[1]}" = "docker network rm k3d-oss-platform" ]
  [ "${lines[2]}" = "docker volume rm k3d-oss-platform-images" ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "a leftover network with no cluster is removed and reported as PASS" {
  printf 'k3d-oss-platform\n' >"$D/networks"
  run delete_cluster
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed network k3d-oss-platform"*"PASS network"* ]]
  grep -qx 'docker network rm k3d-oss-platform' "$CALLS"
  run ! grep -q '^k3d cluster delete' "$CALLS"
}

@test "a network with containers attached is kept and reported as FAIL with their names" {
  printf 'k3d-oss-platform\n' >"$D/networks"
  printf 'debug-shell other-tool \n' >"$D/attached"
  run delete_cluster
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL network: the network k3d-oss-platform remains, with containers attached: debug-shell other-tool"* ]]
  run ! grep -q '^docker network rm' "$CALLS"
}

@test "k3d-oss-platform-sentinel is never removed, even if a listing returned it" {
  a_cluster
  printf 'k3d-oss-platform-sentinel\n' >>"$D/networks"
  run delete_cluster
  grep -qx 'k3d-oss-platform-sentinel' "$D/networks"
  run ! grep -q 'network rm k3d-oss-platform-sentinel' "$CALLS"
}

@test "a registry port that still listens fails the proof" {
  export FAKE_SS_OUTPUT="LISTEN 0 4096 127.0.0.1:30000 0.0.0.0:*"
  run delete_cluster
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL listeners: registry ports still listening: 30000"* ]]
}
