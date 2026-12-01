#!/usr/bin/env bats
# The repository itself passes every offline check of the OpenChoreo core except render, which
# check-openchoreo.bats and the real `just check` cover.

load ../helpers
load fixture

setup() {
  common_setup
}

@test "the repository passes every static check" {
  run "$REPO_ROOT/scripts/openchoreo/check-openchoreo.sh" pins vendored notice no-remote no-defaults urls thunder defaults contract ports docs
  [ "$status" -eq 0 ]
  [[ "$output" == *"11 passed, 0 failed"* ]]
}

@test "an unknown check is refused" {
  run "$REPO_ROOT/scripts/openchoreo/check-openchoreo.sh" nonesuch
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown check 'nonesuch'"* ]]
}

@test "render refuses a tree other than the repository" {
  make_root
  run_checks render
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL render: render checks only the repository itself"* ]]
}
