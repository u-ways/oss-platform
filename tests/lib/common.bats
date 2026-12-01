#!/usr/bin/env bats
# Tests for scripts/lib/common.sh.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
}

@test "ROOT is the repository's top level" {
  [ "$ROOT" = "$REPO_ROOT" ]
  [ -f "$ROOT/versions.env" ]
}

@test "OSS_PLATFORM_HOME keeps a value that is already set" {
  [ "$OSS_PLATFORM_HOME" = "$BATS_TEST_TMPDIR/store" ]
}

@test "log and warn write to stderr only" {
  run --separate-stderr log "hello"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$stderr" = "hello" ]
  run --separate-stderr warn "careful"
  [ -z "$output" ]
  [ "$stderr" = "warning: careful" ]
}

@test "die exits 1 by default and with a given status" {
  run die "broken"
  [ "$status" -eq 1 ]
  [ "$output" = "error: broken" ]
  run die 75 "busy"
  [ "$status" -eq 75 ]
  [ "$output" = "error: busy" ]
}

@test "require_cmd passes for present commands and names every missing one" {
  run require_cmd bash git
  [ "$status" -eq 0 ]
  run require_cmd bash no-such-cmd-a no-such-cmd-b
  [ "$status" -eq 1 ]
  [[ "$output" == *"no-such-cmd-a no-such-cmd-b"* ]]
}

@test "load_versions exports the file's keys" {
  printf 'FOO_VERSION=1.2.3\nTOOLS_X="a b"\n' >"$BATS_TEST_TMPDIR/versions.env"
  OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env" load_versions FOO_VERSION
  [ "$FOO_VERSION" = "1.2.3" ]
  [ "$TOOLS_X" = "a b" ]
  run bash -c 'printf "%s" "$FOO_VERSION"'
  [ "$output" = "1.2.3" ]
}

@test "load_versions dies naming a missing key" {
  printf 'FOO_VERSION=1.2.3\n' >"$BATS_TEST_TMPDIR/versions.env"
  OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env" run load_versions FOO_VERSION BAR_VERSION
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing BAR_VERSION"* ]]
}

@test "load_versions reads the repository's versions.env by default" {
  load_versions JUST_VERSION TOOLS_CHECK TOOLS_SERVER
  [[ "$TOOLS_CHECK" == *just* ]]
}
