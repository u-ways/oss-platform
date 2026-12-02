#!/usr/bin/env bats
# Tests for scripts/team-tenancy/validate-teams.sh (tasks 2.7, 3 of "Team files are checked on
# every change"): both validators run, an invalid quota names the file and the field, an empty
# folder is valid, and a missing check-jsonschema is reported.
# covers: scripts/team-tenancy/validate-teams.sh

load ../helpers
load fixture

setup() {
  tt_setup
  [[ -x "$REPO_ROOT/tools/.venv/bin/check-jsonschema" ]] || skip "needs tools/.venv (just install-tools)"
}

@test "valid files pass both the model and the schema" {
  tt_team payments
  run scripts/team-tenancy/validate-teams.sh
  [ "$status" -eq 0 ]
  [ "$output" = "valid: payments" ]
}

@test "an invalid quota names the file and the field, from both validators" {
  tt_team payments 'name: payments' 'displayName: Payments' 'codeowners: [u-ways]' 'quota: {memory: 8GB}'
  run scripts/team-tenancy/validate-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *'payments.yaml: quota.memory: "8GB" is not whole Mi or Gi'* ]]
  [[ "$output" == *"error: schema:"* ]]
}

@test "an empty scratch folder is valid" {
  run scripts/team-tenancy/validate-teams.sh "$TEAMS"
  [ "$status" -eq 0 ]
  [ "$output" = "no teams" ]
}

@test "a missing check-jsonschema is named" {
  tt_team payments
  TT_CHECK_JSONSCHEMA="$BATS_TEST_TMPDIR/none" run scripts/team-tenancy/validate-teams.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"check-jsonschema not found"* ]]
}
