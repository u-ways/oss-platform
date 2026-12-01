#!/usr/bin/env bats
# Tests for scripts/foundation/run-kubectl.sh.

load ../helpers

setup() {
  common_setup
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
}

@test "arguments with spaces reach kubectl unchanged" {
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *) printf "[%s]" "$@" >"$BATS_TEST_TMPDIR/argv" ;;
esac'
  run "$REPO_ROOT/scripts/foundation/run-kubectl.sh" get pods -l "app=a b" --field-selector "status.phase!=Running"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/argv")" = "[get][pods][-l][app=a b][--field-selector][status.phase!=Running]" ]
}

@test "kubectl's exit code and output are returned" {
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *) echo "Error from server (NotFound): pods \"does-not-exist\" not found" >&2; exit 7 ;;
esac'
  run "$REPO_ROOT/scripts/foundation/run-kubectl.sh" get pod does-not-exist
  [ "$status" -eq 7 ]
  [[ "$output" == *'pods "does-not-exist" not found'* ]]
}

@test "it stops before kubectl when the cluster is missing" {
  rm "$XDG_STATE_HOME/oss-platform/kubeconfig"
  run "$REPO_ROOT/scripts/foundation/run-kubectl.sh" delete pod x
  [ "$status" -eq 1 ]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -q '^kubectl delete' "$CALLS"
}
