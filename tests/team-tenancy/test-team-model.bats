#!/usr/bin/env bats
# Tests for scripts/team-tenancy/test-team-model.sh (task 4.6): an unknown suite is refused, and a
# suite that finds no tests fails rather than passing vacuously.
# covers: scripts/team-tenancy/test-team-model.sh

load ../helpers
load fixture

setup() {
  tt_setup
  export TT_TESTS_DIR="$BATS_TEST_TMPDIR/empty"
  mkdir -p "$TT_TESTS_DIR"
}

@test "an unknown test suite is refused" {
  run scripts/team-tenancy/test-team-model.sh nonsense
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown suite"* ]]
}

@test "a unittest suite that finds no tests fails" {
  run scripts/team-tenancy/test-team-model.sh unittest
  [ "$status" -eq 1 ]
  [[ "$output" == *"unittest found no tests"* ]]
}

@test "a bats suite that finds no tests fails" {
  run scripts/team-tenancy/test-team-model.sh bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"bats found no tests"* ]]
}
