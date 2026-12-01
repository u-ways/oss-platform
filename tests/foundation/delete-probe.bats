#!/usr/bin/env bats
# Tests for scripts/foundation/delete-probe.sh.

load ../helpers

setup() {
  common_setup
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
}

@test "it deletes the probe namespace and waits for it to go" {
  run "$REPO_ROOT/scripts/foundation/delete-probe.sh"
  [ "$status" -eq 0 ]
  grep -qE '^kubectl delete namespace oss-platform-probe --ignore-not-found --wait=true --timeout=[0-9]+s$' "$CALLS"
}

@test "a missing namespace is not an error" {
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "delete namespace oss-platform-probe --ignore-not-found"*) exit 0 ;;
  *) exit 1 ;;
esac'
  run "$REPO_ROOT/scripts/foundation/delete-probe.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the probe namespace oss-platform-probe is gone"* ]]
}
