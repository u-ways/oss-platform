#!/usr/bin/env bats
# Tests for scripts/runtime-security/verify-runtime-security.sh (task 6.2): it checks the cluster
# and exports the pins, then hands over to runtime_check.py verify; it refuses arguments and stops
# on a missing cluster.
# covers: scripts/runtime-security/verify-runtime-security.sh

load ../helpers
load fixture

setup() {
  rs_recipe_setup
  rs_fake_python
}

@test "verify-runtime-security hands over to runtime_check.py verify with the pins exported" {
  run "$REPO_ROOT/scripts/runtime-security/verify-runtime-security.sh"
  [ "$status" -eq 0 ]
  tail -1 "$CALLS.python" | grep -qxF "python3 $REPO_ROOT/scripts/runtime-security/runtime_check.py verify FALCO_VERSION=0.0.2 FALCO_TEST_IMAGE=docker.io/library/busybox:0.0.7@sha256:$(rs_hex 2)"
  grep -q '^kubectl get --raw /readyz' "$CALLS"
}

@test "verify-runtime-security refuses arguments and stops on a missing cluster" {
  run "$REPO_ROOT/scripts/runtime-security/verify-runtime-security.sh" extra
  [ "$status" -eq 2 ]
  rm "$XDG_STATE_HOME/oss-platform/kubeconfig"
  run "$REPO_ROOT/scripts/runtime-security/verify-runtime-security.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"just create-cluster"* ]]
  [ ! -e "$CALLS.python" ]
}
