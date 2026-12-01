#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/lib.sh: Rollout discovery by OpenChoreo labels (zero, one
# and two matches) and the probe's input files.

load ../helpers
load fixture

setup() {
  pd_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  # shellcheck source=scripts/lib/kube.sh
  source "$REPO_ROOT/scripts/lib/kube.sh"
  # shellcheck source=scripts/progressive-delivery/lib.sh
  source "$REPO_ROOT/scripts/progressive-delivery/lib.sh"
  fake kubectl 'printf "%b" "${FAKE_KUBECTL_OUTPUT:-}"; exit "${FAKE_KUBECTL_STATUS:-0}"'
}

@test "one match sets the namespace and name, selected by the three OpenChoreo labels" {
  export FAKE_KUBECTL_OUTPUT='dp-default-rollout-drill-production-1a2b3c4d rollout-drill\n'
  find_rollout rollout-drill
  [ "$ROLLOUT_NS" = dp-default-rollout-drill-production-1a2b3c4d ]
  [ "$ROLLOUT_NAME" = rollout-drill ]
  grep -q -- '-l openchoreo.dev/component=rollout-drill,openchoreo.dev/namespace=default,openchoreo.dev/environment=production' "$CALLS"
  grep -q "KUBECONFIG=$XDG_STATE_HOME/oss-platform/kubeconfig" "$KUBE_ENV_LOG"
}

@test "the OpenChoreo namespace is passed on" {
  export FAKE_KUBECTL_OUTPUT='dp-team-a-shop-production-1a2b3c4d api\n'
  find_rollout api team-a
  grep -q -- 'openchoreo.dev/namespace=team-a,' "$CALLS"
}

@test "no match fails and says so" {
  export FAKE_KUBECTL_OUTPUT=''
  run find_rollout rollout-drill
  [ "$status" -eq 1 ]
  [ "$output" = "no production Rollout for component rollout-drill in OpenChoreo namespace default" ]
}

@test "two matches fail and list both" {
  export FAKE_KUBECTL_OUTPUT='ns-a rollout-drill\nns-b rollout-drill\n'
  run find_rollout rollout-drill
  [ "$status" -eq 1 ]
  [[ "${lines[0]}" == "several production Rollouts for component rollout-drill"* ]]
  [ "${lines[1]}" = "  ns-a rollout-drill" ]
  [ "${lines[2]}" = "  ns-b rollout-drill" ]
}

@test "a failing list (no CRD) is reported" {
  export FAKE_KUBECTL_STATUS=1
  run find_rollout rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot list Rollouts"* ]]
}

@test "the probe's inputs are the Dockerfile, its ignore file, go.mod and the Go files, sorted" {
  run probe_inputs
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = .dockerignore ]
  [[ " ${lines[*]} " == *" Dockerfile "* && " ${lines[*]} " == *" go.mod "* && " ${lines[*]} " == *" main.go "* ]]
  [[ " ${lines[*]} " != *" README.md "* ]]
  [ "$(printf '%s\n' "${lines[@]}" | LC_ALL=C sort)" = "$output" ]
}
