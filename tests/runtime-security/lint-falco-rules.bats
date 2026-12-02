#!/usr/bin/env bats
# Tests for scripts/runtime-security/lint-falco-rules.sh (task 3.2): the platform rules pass after
# the pinned stable ruleset in the pinned Falco image; a broken condition and an undefined
# oss_platform_ name each fail and are named; a tampered stable rules file is refused. Needs
# docker, like the lint itself.
# covers: scripts/runtime-security/lint-falco-rules.sh

load ../helpers
load fixture

setup() {
  rs_setup
}

@test "the platform rules file is valid" {
  run "$REPO_ROOT/scripts/runtime-security/lint-falco-rules.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"platform/runtime-security/falco/rules/oss-platform-rules.yaml: valid (Falco "* ]]
}

@test "a condition with an undefined macro fails and names the file and the macro" {
  run "$REPO_ROOT/scripts/runtime-security/lint-falco-rules.sh" "$REPO_ROOT/tests/runtime-security/fixtures/broken-rules.yaml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tests/runtime-security/fixtures/broken-rules.yaml: Invalid"* ]]
  [[ "$output" == *"Undefined macro 'fixture_undefined_macro'"* ]]
}

@test "an undefined oss_platform_ list fails and is named, although Falco accepts the file" {
  run "$REPO_ROOT/scripts/runtime-security/lint-falco-rules.sh" "$REPO_ROOT/tests/runtime-security/fixtures/unknown-list-rules.yaml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown-list-rules.yaml: oss_platform_fixture_namespace_list is used in a condition but not defined"* ]]
  [[ "$output" != *"oss_platform_fixture_namespaces is used"* ]]
}

@test "a stable rules file that does not match its checksum is deleted and refused" {
  export OSS_FALCO_CACHE="$BATS_TEST_TMPDIR/falco"
  mkdir -p "$OSS_FALCO_CACHE"
  sum="$(grep '^FALCO_RULES_FILE_SHA256=' "$REPO_ROOT/versions.env" | cut -d= -f2)"
  printf -- '- macro: tampered\n  condition: (evt.num=0)\n' >"$OSS_FALCO_CACHE/falco_rules-${sum:0:12}.yaml"
  run "$REPO_ROOT/scripts/runtime-security/lint-falco-rules.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch for the stable Falco rules"*"expected $sum"* ]]
  [ ! -e "$OSS_FALCO_CACHE/falco_rules-${sum:0:12}.yaml" ]
}

@test "a missing rules file is refused" {
  run "$REPO_ROOT/scripts/runtime-security/lint-falco-rules.sh" "$BATS_TEST_TMPDIR/nope.yaml"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rules file not found"* ]]
}
