#!/usr/bin/env bats
# Tests for scripts/team-tenancy/check-teams.sh and test-team-model.sh (tasks 2.7 and 4.6): an
# invalid team file fails the check and a clean folder passes, an unknown check is named, a type
# error in a scratch copy of the controller fails the types check, and the journey check finds a
# recipe that does not exist.
# covers: scripts/team-tenancy/check-teams.sh
# covers: scripts/team-tenancy/test-team-model.sh

load ../helpers
load fixture

setup() {
  tt_setup
  [[ -x "$REPO_ROOT/tools/.venv/bin/mypy" ]] || skip "needs tools/.venv (just install-tools)"
  unset TEAMS_DIR
}

@test "an invalid team file copied into teams/ fails, and passes again once removed" {
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/platform" "$REPO_ROOT/teams" "$COPY/"
  ln -s "$REPO_ROOT/tools" "$COPY/tools"
  cp "$REPO_ROOT/tests/team-tenancy/fixtures/invalid/quota-memory.yaml" "$COPY/teams/payments.yaml"
  run "$COPY/scripts/team-tenancy/check-teams.sh" --no-bats validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL validate"* ]]
  cp "$REPO_ROOT/teams/payments.yaml" "$COPY/teams/payments.yaml"
  run "$COPY/scripts/team-tenancy/check-teams.sh" --no-bats validate
  [ "$status" -eq 0 ]
}

@test "a type error in a scratch copy fails the types check" {
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/platform" "$COPY/"
  ln -s "$REPO_ROOT/tools" "$COPY/tools"
  printf '\n\ndef broken() -> int:\n    return "not an int"\n' >>"$COPY/platform/team-tenancy/controller/teams_controller/model.py"
  run "$COPY/scripts/team-tenancy/check-teams.sh" --no-bats types
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL types"* ]]
}

@test "the journey check names a recipe that does not exist" {
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/docs"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/just" "$REPO_ROOT/justfile" "$COPY/"
  printf '# Teams\n\n## Team journey\n\nRun `just plan-teams`, then `just publish-everything`.\n' >"$COPY/docs/team-tenancy.md"
  run "$COPY/scripts/team-tenancy/check-teams.sh" --no-bats journey
  [ "$status" -eq 1 ]
  [[ "$output" == *"publish-everything"* ]]
}

@test "an unknown check is named" {
  run scripts/team-tenancy/check-teams.sh --no-bats nonsense
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL nonsense: unknown check"* ]]
}

@test "an unknown test suite is refused" {
  run scripts/team-tenancy/test-team-model.sh nonsense
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown suite"* ]]
}
