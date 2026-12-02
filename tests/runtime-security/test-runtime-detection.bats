#!/usr/bin/env bats
# Tests for scripts/runtime-security/test-runtime-detection.sh (task 6.1): it checks the cluster
# and exports the pins, then hands over to runtime_check.py test; it refuses arguments.
# covers: scripts/runtime-security/test-runtime-detection.sh

load ../helpers
load fixture

setup() {
  rs_recipe_setup
  rs_fake_python
}

@test "test-runtime-detection hands over to runtime_check.py test with the pins exported" {
  run "$REPO_ROOT/scripts/runtime-security/test-runtime-detection.sh"
  [ "$status" -eq 0 ]
  tail -1 "$CALLS.python" | grep -qxF "python3 $REPO_ROOT/scripts/runtime-security/runtime_check.py test FALCO_VERSION=0.0.2 FALCO_TEST_IMAGE=docker.io/library/busybox:0.0.7@sha256:$(rs_hex 2)"
  grep -q '^kubectl get --raw /readyz' "$CALLS"
}

@test "test-runtime-detection refuses arguments before anything runs" {
  run "$REPO_ROOT/scripts/runtime-security/test-runtime-detection.sh" extra
  [ "$status" -eq 2 ]
  [ ! -e "$CALLS.python" ]
}
