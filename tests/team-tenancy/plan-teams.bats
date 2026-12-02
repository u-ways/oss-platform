#!/usr/bin/env bats
# Tests for scripts/team-tenancy/plan-teams.sh and show-team-status.sh against a fake kubectl
# (task 6.3): the rendered snapshot goes to the controller's planner on stdin with kubectl exec -i
# and no TTY, and the status runs the controller's own status command; both refuse without the
# controller.
# covers: scripts/team-tenancy/plan-teams.sh
# covers: scripts/team-tenancy/show-team-status.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_team payments
  export FAKE_NO_CONTROLLER=""
  tt_fake_kubectl '
case "$*" in
  *"get deployment teams-controller"*) [[ -z "$FAKE_NO_CONTROLLER" ]] || exit 1 ;;
  *"exec -i deployment/teams-controller"*) cat >"$BATS_TEST_TMPDIR/plan-stdin"; echo "snapshot planned" ;;
  *"exec deployment/teams-controller"*) echo "hash       abc" ;;
esac
exit 0'
}

@test "the plan runs in the controller pod on the rendered snapshot, without a TTY" {
  run scripts/team-tenancy/plan-teams.sh
  [ "$status" -eq 0 ]
  [ "$output" = "snapshot planned" ]
  grep -q 'kubectl -n oss-platform-teams exec -i deployment/teams-controller -c controller -- python -B -m teams_controller plan --source -' "$CALLS"
  run ! grep -qE 'exec .*-t|-it ' "$CALLS"
  [ "$(head -1 "$BATS_TEST_TMPDIR/plan-stdin")" = "$(scripts/team-tenancy/render-source.sh | head -1)" ]
}

@test "an invalid team file is reported before the cluster is asked" {
  tt_team payments 'name: payments' 'displayName: Payments' 'codeowners: ["@u"]'
  run scripts/team-tenancy/plan-teams.sh
  [ "$status" -eq 1 ]
  run ! grep -q exec "$CALLS"
}

@test "the status runs the controller's status command" {
  run scripts/team-tenancy/show-team-status.sh
  [ "$status" -eq 0 ]
  [ "$output" = "hash       abc" ]
  grep -q 'exec deployment/teams-controller -c controller -- python -B -m teams_controller status$' "$CALLS"
  run scripts/team-tenancy/show-team-status.sh --json
  grep -q 'teams_controller status --json' "$CALLS"
}

@test "both refuse without the controller" {
  export FAKE_NO_CONTROLLER=1
  run scripts/team-tenancy/plan-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"just install-team-tenancy"* ]]
  run scripts/team-tenancy/show-team-status.sh
  [ "$status" -eq 1 ]
}
