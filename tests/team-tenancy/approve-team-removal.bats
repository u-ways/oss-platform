#!/usr/bin/env bats
# Tests for scripts/team-tenancy/approve-team-removal.sh against a fake kubectl (task 6.2): a
# matching hash sets the annotation and names the teams, a stale hash and a malformed one change
# nothing.
# covers: scripts/team-tenancy/approve-team-removal.sh

load ../helpers
load fixture

setup() {
  tt_setup
  PUBLISHED="$(printf '%064d' 1)"
  export PUBLISHED FAKE_STATUS
  FAKE_STATUS="$(tt_status_json "$PUBLISHED" '["e2e-e","e2e-f","e2e-g"]')"
  tt_fake_kubectl '
case "$*" in
  *"get configmap teams-source -o go-template"*) printf "%s" "$PUBLISHED" ;;
  *"get configmap teams-status -o go-template"*) printf "%s" "$FAKE_STATUS" ;;
esac
exit 0'
}

@test "the published hash is approved and the teams it removes are named" {
  run scripts/team-tenancy/approve-team-removal.sh "$PUBLISHED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"this approves removing: e2e-e, e2e-f, e2e-g"* ]]
  grep -q "annotate --overwrite configmap teams-source oss-platform.dev/approve-mass-removal=$PUBLISHED" "$CALLS"
}

@test "a stale hash is refused and nothing is annotated" {
  run scripts/team-tenancy/approve-team-removal.sh "$(printf '%064d' 2)"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing"* ]]
  run ! grep -q annotate "$CALLS"
}

@test "a malformed hash is refused before any cluster call" {
  run scripts/team-tenancy/approve-team-removal.sh ABC123
  [ "$status" -eq 2 ]
  [[ "$output" == *"is not a snapshot hash"* ]]
  run ! grep -q '^kubectl' "$CALLS"
}
