#!/usr/bin/env bats
# Tests for scripts/team-tenancy/test-team-tenancy.sh (task 7.4): it refuses a cluster that is not
# the platform's and passes its arguments and the probe image pin to test_team_tenancy.py, whose
# check ids are the documented contract. The steps themselves run only on the server.
# covers: scripts/team-tenancy/test-team-tenancy.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_versions
  fake python3 'echo "python3 $* probe=${TEAMS_PROBE_IMAGE:-}"'
  tt_fake_kubectl 'exit 0'
}

@test "test-team-tenancy runs the steps with the probe image pin" {
  run scripts/team-tenancy/test-team-tenancy.sh --steps 1,2
  [ "$status" -eq 0 ]
  [[ "$output" == *"test_team_tenancy.py --steps 1,2"*"probe=registry.example.test/busybox:1@sha256:"* ]]
}

@test "test-team-tenancy refuses another cluster" {
  fake kubectl 'case "$*" in "config current-context") echo other ;; esac'
  run scripts/team-tenancy/test-team-tenancy.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"not k3d-oss-platform"* ]]
}

@test "the test-team-tenancy check ids are the documented contract" {
  grep -q '"cleanup"' "$REPO_ROOT/scripts/team-tenancy/test_team_tenancy.py"
  for id in $(sed -n '/^TEST_IDS = \[/,/^\]/p' "$REPO_ROOT/scripts/team-tenancy/test_team_tenancy.py" | grep -oE '"[a-z0-9-]+"' | tr -d '"'); do
    grep -q "\`$id\`" "$REPO_ROOT/docs/team-tenancy.md" || { echo "check id $id is not in docs/team-tenancy.md"; return 1; }
  done
}
