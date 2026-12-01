#!/usr/bin/env bats
# Tests for scripts/observability/show-grafana-password.sh: it prints only the Secret's value.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_prometheus
}

@test "it prints the generated password and nothing else" {
  run "$REPO_ROOT/scripts/observability/show-grafana-password.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$OBS_TEST_PASSWORD" ]
  grep -q 'get secret grafana-admin' "$CALLS"
}

@test "a missing Secret points at the install" {
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *) echo "Error from server (NotFound)" >&2; exit 1 ;;
esac'
  run "$REPO_ROOT/scripts/observability/show-grafana-password.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"just install-observability"* ]]
}

@test "no cluster stops it before any Secret is read" {
  rm "$XDG_STATE_HOME/oss-platform/kubeconfig"
  run "$REPO_ROOT/scripts/observability/show-grafana-password.sh"
  [ "$status" -eq 1 ]
  refute grep -q 'get secret' "$CALLS"
}
