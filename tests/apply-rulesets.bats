#!/usr/bin/env bats
# Tests for scripts/apply-rulesets.sh with a fake gh, from a scratch checkout holding the
# repository's ruleset files.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/.github"
  cp "$REPO_ROOT/scripts/apply-rulesets.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  cp -R "$REPO_ROOT/.github/rulesets" "$CO/.github/"
  export OSS_PLATFORM_REPO=octo/repo
  fake gh 'if [[ "$1" == api && "$2" == --paginate ]]; then printf "%s" "${FAKE_RULESETS:-[]}"; fi'
}

apply() {
  "$CO/scripts/apply-rulesets.sh"
}

@test "missing managed rulesets are created" {
  run apply
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "created Managed: main" ]
  [ "${lines[1]}" = "created Managed: release tags" ]
  grep -qx "gh api --method POST repos/octo/repo/rulesets --input $CO/.github/rulesets/main.json" "$CALLS"
  grep -qx "gh api --method POST repos/octo/repo/rulesets --input $CO/.github/rulesets/release-tags.json" "$CALLS"
}

@test "existing managed rulesets are updated by id, and an unmanaged one is untouched" {
  export FAKE_RULESETS='[{"id":11,"name":"Managed: main"},{"id":12,"name":"Experiment"},{"id":13,"name":"Managed: release tags"}]'
  run apply
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "updated Managed: main" ]
  [ "${lines[1]}" = "updated Managed: release tags" ]
  grep -qx "gh api --method PUT repos/octo/repo/rulesets/11 --input $CO/.github/rulesets/main.json" "$CALLS"
  grep -qx "gh api --method PUT repos/octo/repo/rulesets/13 --input $CO/.github/rulesets/release-tags.json" "$CALLS"
  run grep -c 'rulesets/12' "$CALLS"
  [ "$output" = "0" ]
  run grep -c 'POST' "$CALLS"
  [ "$output" = "0" ]
}

@test "paginated listings are merged" {
  export FAKE_RULESETS='[{"id":11,"name":"Managed: main"}][{"id":13,"name":"Managed: release tags"}]'
  run apply
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "updated Managed: release tags" ]
}

@test "a managed ruleset without a file is only warned about" {
  export FAKE_RULESETS='[{"id":14,"name":"Managed: old"}]'
  run apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: the managed ruleset 'Managed: old' has no file"* ]]
  run grep -c -E 'DELETE|rulesets/14' "$CALLS"
  [ "$output" = "0" ]
}

@test "a file without the Managed: prefix is rejected before any call" {
  jq '.name = "main"' "$CO/.github/rulesets/main.json" >"$BATS_TEST_TMPDIR/x" && mv "$BATS_TEST_TMPDIR/x" "$CO/.github/rulesets/main.json"
  run apply
  [ "$status" -eq 1 ]
  [[ "$output" == *".github/rulesets/main.json: a managed ruleset's name must start with 'Managed: ' (found 'main')"* ]]
  [ ! -f "$CALLS" ]
}

@test "the repository defaults to gh repo view" {
  unset OSS_PLATFORM_REPO
  fake gh 'if [[ "$1" == repo ]]; then echo other/repo; fi; if [[ "$2" == --paginate ]]; then echo "[]"; fi'
  run apply
  [ "$status" -eq 0 ]
  grep -q "POST repos/other/repo/rulesets" "$CALLS"
}
