#!/usr/bin/env bats
# Tests for scripts/runtime-security/start-falco-demo.sh (task 6.6): without a terminal it stops at
# once and creates nothing; with one it hands over to runtime_check.py demo with the pins exported.
# covers: scripts/runtime-security/start-falco-demo.sh

load ../helpers
load fixture

setup() {
  rs_recipe_setup
  rs_fake_python
}

@test "start-falco-demo without a terminal stops at once and points to the unattended test" {
  run "$REPO_ROOT/scripts/runtime-security/start-falco-demo.sh" </dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"start-falco-demo needs a terminal; use just test-runtime-detection for unattended runs"* ]]
  [ ! -s "$CALLS" ]
  [ ! -e "$CALLS.python" ]
}

@test "start-falco-demo with a terminal hands over to the demo" {
  command -v script >/dev/null || skip "util-linux script is not installed"
  rm "$BATS_TEST_TMPDIR/bin/script"
  run script -qec "$REPO_ROOT/scripts/runtime-security/start-falco-demo.sh" /dev/null
  grep -q "runtime_check.py demo FALCO_VERSION=0.0.2" "$CALLS.python"
}
