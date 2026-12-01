#!/usr/bin/env bats
# Tests for the root justfile: tool resolution, listing and strict shell.

load helpers

setup() {
  common_setup
}

@test "recipes resolve tools from the checkout's .tools/bin first" {
  run just --justfile "$REPO_ROOT/justfile" --evaluate PATH
  [ "$status" -eq 0 ]
  [[ "$output" == "$REPO_ROOT/.tools/bin:"* ]]
}

@test "just with no arguments lists the recipes under their groups" {
  cd "$REPO_ROOT"
  run just
  [ "$status" -eq 0 ]
  [[ "$output" == *"[tools]"* ]]
  [[ "$output" == *"[check]"* ]]
  [[ "$output" == *"install-tools"*"# Install the pinned tools"* ]]
  [[ "$output" == *"check-lint"* ]]
}

@test "recipes run bash in strict mode" {
  run just --justfile "$REPO_ROOT/justfile" --evaluate
  [ "$status" -eq 0 ]
  grep -qx 'set shell := \["bash", "-euo", "pipefail", "-c"\]' "$REPO_ROOT/justfile"
}

@test "a failing line or an unset variable stops a recipe" {
  fix="$BATS_TEST_TMPDIR/strict"
  mkdir -p "$fix"
  head -n "$(grep -n '^set dotenv-load' "$REPO_ROOT/justfile" | cut -d: -f1)" "$REPO_ROOT/justfile" >"$fix/justfile"
  printf '\nfail-early:\n    false\n    echo after\n\nunset-var:\n    echo "$NOT_SET_ANYWHERE"\n    echo after\n' >>"$fix/justfile"
  run just --justfile "$fix/justfile" fail-early
  [ "$status" -ne 0 ]
  [[ "$output" != *after* ]]
  run just --justfile "$fix/justfile" unset-var
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT_SET_ANYWHERE: unbound variable"* ]]
}
