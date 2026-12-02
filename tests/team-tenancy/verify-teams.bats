#!/usr/bin/env bats
# Tests for scripts/team-tenancy/verify-teams.sh (task 7.1): it refuses a cluster that is not the
# platform's and passes its arguments and the controller image pin to verify_teams.py, whose check
# ids are the documented contract. The checks themselves run only on the server (their logic is
# unit-tested in test_verify_teams.py).
# covers: scripts/team-tenancy/verify-teams.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_versions
  fake python3 'echo "python3 $* image=${TEAMS_CONTROLLER_IMAGE:-}"'
  tt_fake_kubectl 'exit 0'
}

@test "verify-teams runs the checks with the controller image pin" {
  run scripts/team-tenancy/verify-teams.sh teams-in-sync
  [ "$status" -eq 0 ]
  [[ "$output" == *"verify_teams.py teams-in-sync image=registry.example.test/python:3@sha256:"* ]]
}

@test "verify-teams refuses another cluster" {
  fake kubectl 'case "$*" in "config current-context") echo other ;; esac'
  run scripts/team-tenancy/verify-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"not k3d-oss-platform"* ]]
}

@test "the verify-teams check ids are the documented contract" {
  grep -q '"teams-in-sync",' "$REPO_ROOT/scripts/team-tenancy/verify_teams.py"
  for id in $(sed -n '/^VERIFY_IDS = \[/,/^\]/p' "$REPO_ROOT/scripts/team-tenancy/verify_teams.py" | grep -oE '"[a-z0-9-]+"' | tr -d '"'); do
    grep -q "\`$id\`" "$REPO_ROOT/docs/team-tenancy.md" || { echo "check id $id is not in docs/team-tenancy.md"; return 1; }
  done
}
