#!/usr/bin/env bats
# Tests for scripts/publish-release.sh with a fake gh.

load helpers

setup() {
  common_setup
  fake gh 'if [[ "$1 $2" == "release list" ]]; then printf "%s" "${FAKE_DRAFTS:-}"; fi'
}

publish() {
  "$REPO_ROOT/scripts/publish-release.sh"
}

@test "publishes the one draft as the latest release" {
  export FAKE_DRAFTS=$'v0.1.0\n'
  run publish
  [ "$status" -eq 0 ]
  [[ "$output" == *"published v0.1.0"* ]]
  run calls
  [ "${lines[-1]}" = "gh release edit v0.1.0 --draft=false --latest" ]
}

@test "refuses when there is no draft" {
  run publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected exactly one draft release, found 0"* ]]
  run grep -c '^gh release edit' "$CALLS"
  [ "$output" = "0" ]
}

@test "refuses when there are several drafts" {
  export FAKE_DRAFTS=$'v0.2.0\nv0.3.0\n'
  run publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"found 2: v0.2.0 v0.3.0"* ]]
  run grep -c '^gh release edit' "$CALLS"
  [ "$output" = "0" ]
}
