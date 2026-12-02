#!/usr/bin/env bats
# Tests for scripts/team-tenancy/apply-teams.sh against a fake kubectl (task 6.1): an empty set is
# refused before any cluster call, nothing is published without the controller, an approval for an
# older hash is cleared, the published ConfigMap carries the snapshot and its hash, the wait times
# out with a hint, the team states and the approve command are printed, and check-jsonschema is
# never called.
# covers: scripts/team-tenancy/apply-teams.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_team payments
  export TT_APPLY_WAIT=2 FAKE_APPROVAL="" FAKE_PUBLISHED="" FAKE_STATUS="" FAKE_NO_CONTROLLER=""
  fake check-jsonschema
  tt_fake_kubectl '
case "$*" in
  *"get deployment teams-controller"*) [[ -z "$FAKE_NO_CONTROLLER" ]] || exit 1 ;;
  *"get configmap teams-source -o go-template"*approve-mass-removal*) printf "%s" "$FAKE_APPROVAL" ;;
  *"get configmap teams-source -o go-template"*source-sha256*) printf "%s" "$FAKE_PUBLISHED" ;;
  *"get configmap teams-status -o go-template"*) printf "%s" "$FAKE_STATUS" ;;
esac
exit 0'
  HASH="$(scripts/team-tenancy/render-source.sh | head -1)"
  export HASH
}

@test "an empty folder is refused before any cluster call" {
  rm "$TEAMS/payments.yaml"
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"publishing an empty set is refused"* ]]
  run ! grep -q '^kubectl' "$CALLS"
}

@test "nothing is published when the controller is absent" {
  export FAKE_NO_CONTROLLER=1
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"just install-team-tenancy"* ]]
  run ! grep -q 'apply --server-side' "$CALLS"
}

@test "the snapshot is published with its hash, an approval of the previous snapshot is cleared, and the states are printed" {
  FAKE_APPROVAL="$(printf '%064d' 7)"
  FAKE_PUBLISHED="$FAKE_APPROVAL"
  export FAKE_APPROVAL FAKE_PUBLISHED
  FAKE_STATUS="$(tt_status_json "$HASH")"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 0 ]
  grep -q 'annotate configmap teams-source oss-platform.dev/approve-mass-removal-' "$CALLS"
  jq -e --arg h "$HASH" '.metadata.annotations["oss-platform.dev/source-sha256"] == $h and (.data["teams.json"] | fromjson | .teams[0].name == "payments")' \
    <(sed '/^---$/,$d' "$KUBECTL_STDIN_LOG") >/dev/null
  [[ "$output" == *"published snapshot $HASH"* ]]
  [[ "$output" == *"payments"*"ready"* ]]
}

@test "an approval that equals the new hash is still cleared when another snapshot is published" {
  FAKE_PUBLISHED="$(printf '%064d' 8)"
  export FAKE_APPROVAL="$HASH" FAKE_PUBLISHED
  FAKE_STATUS="$(tt_status_json "$HASH")"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 0 ]
  grep -q 'approve-mass-removal-' "$CALLS"
}

@test "re-publishing the approved snapshot keeps its approval" {
  export FAKE_APPROVAL="$HASH" FAKE_PUBLISHED="$HASH"
  FAKE_STATUS="$(tt_status_json "$HASH")"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 0 ]
  run ! grep -q 'approve-mass-removal-' "$CALLS"
}

@test "a blocked removal prints the approve command" {
  FAKE_STATUS="$(tt_status_json "$HASH" '["a","b","c"]')"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"just approve-team-removal $HASH"* ]]
}

@test "the wait times out with a hint when the controller does not observe the snapshot" {
  FAKE_STATUS="$(tt_status_json "$(printf '%064d' 9)")"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not observe snapshot $HASH within 2s"* ]]
}

@test "check-jsonschema is never called" {
  FAKE_STATUS="$(tt_status_json "$HASH")"
  export FAKE_STATUS
  run scripts/team-tenancy/apply-teams.sh
  [ "$status" -eq 0 ]
  run ! grep -q check-jsonschema "$CALLS"
}
