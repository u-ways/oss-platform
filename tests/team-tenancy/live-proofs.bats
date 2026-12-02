#!/usr/bin/env bats
# Tests for the live entry points scripts/team-tenancy/verify-teams.sh and test-team-tenancy.sh
# (tasks 7.1 and 7.4): each refuses a cluster that is not the platform's and passes its arguments
# and the image pins to its Python checks. The checks themselves run only on the server.
# covers: scripts/team-tenancy/verify-teams.sh
# covers: scripts/team-tenancy/test-team-tenancy.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_versions
  fake python3 'echo "python3 $* image=${TEAMS_CONTROLLER_IMAGE:-} probe=${TEAMS_PROBE_IMAGE:-}"'
  tt_fake_kubectl 'exit 0'
}

@test "verify-teams runs the checks with the controller image pin" {
  run scripts/team-tenancy/verify-teams.sh teams-in-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"verify_teams.py teams-in-sync image=registry.example.test/python:3@sha256:"* ]]
}

@test "test-team-tenancy runs the steps with the probe image pin" {
  run scripts/team-tenancy/test-team-tenancy.sh --steps 1,2
  [ "$status" -eq 0 ]
  [[ "$output" == *"test_team_tenancy.py --steps 1,2"*"probe=registry.example.test/busybox:1@sha256:"* ]]
}

@test "both refuse another cluster" {
  tt_fake_kubectl 'exit 0'
  fake kubectl 'case "$*" in "config current-context") echo other ;; esac'
  run scripts/team-tenancy/verify-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"not k3d-oss-platform"* ]]
  run scripts/team-tenancy/test-team-tenancy.sh
  [ "$status" -eq 1 ]
}

@test "the check ids are the documented contract" {
  grep -q '"teams-in-sync",' "$REPO_ROOT/scripts/team-tenancy/verify_teams.py"
  for id in $(sed -n '/^VERIFY_IDS = \[/,/^\]/p' "$REPO_ROOT/scripts/team-tenancy/verify_teams.py" | grep -oE '"[a-z0-9-]+"' | tr -d '"') \
    $(sed -n '/^TEST_IDS = \[/,/^\]/p' "$REPO_ROOT/scripts/team-tenancy/test_team_tenancy.py" | grep -oE '"[a-z0-9-]+"' | tr -d '"'); do
    grep -q "\`$id\`" "$REPO_ROOT/docs/team-tenancy.md" || { echo "check id $id is not in docs/team-tenancy.md"; return 1; }
  done
}
