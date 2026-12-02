#!/usr/bin/env bats
# Tests for scripts/team-tenancy/show-team-status.sh against a fake kubectl (task 6.3): the status
# runs the controller's own status command in its pod, with --json passed through, and is refused
# without the controller.
# covers: scripts/team-tenancy/show-team-status.sh

load ../helpers
load fixture

setup() {
  tt_setup
  export FAKE_NO_CONTROLLER=""
  tt_fake_kubectl '
case "$*" in
  *"get deployment teams-controller"*) [[ -z "$FAKE_NO_CONTROLLER" ]] || exit 1 ;;
  *"exec deployment/teams-controller"*) echo "hash       abc" ;;
esac
exit 0'
}

@test "the status runs the controller's status command" {
  run scripts/team-tenancy/show-team-status.sh
  [ "$status" -eq 0 ]
  [ "$output" = "hash       abc" ]
  grep -q 'exec deployment/teams-controller -c controller -- python -B -m teams_controller status$' "$CALLS"
  run scripts/team-tenancy/show-team-status.sh --json
  grep -q 'teams_controller status --json' "$CALLS"
}

@test "the status is refused without the controller" {
  export FAKE_NO_CONTROLLER=1
  run scripts/team-tenancy/show-team-status.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"just install-team-tenancy"* ]]
}
