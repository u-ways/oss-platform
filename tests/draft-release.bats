#!/usr/bin/env bats
# Tests for scripts/draft-release.sh with a fake gh, from a scratch git checkout.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib"
  cp "$REPO_ROOT/scripts/draft-release.sh" "$REPO_ROOT/scripts/next-version.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  printf '0\n' >"$CO/.project-version"
  make_repo "$CO"
  git -C "$CO" tag v0.1.0
  HEAD_SHA="$(git -C "$CO" rev-parse HEAD)"
  fake gh 'if [[ "$1 $2" == "release list" ]]; then printf "%s" "${FAKE_DRAFTS:-}"; fi'
}

@test "old drafts are deleted before one draft for the next version is created" {
  export FAKE_DRAFTS=$'v0.2.0\nv0.3.0\n'
  run "$CO/scripts/draft-release.sh"
  [ "$status" -eq 0 ]
  run calls
  [ "${lines[0]}" = "gh release list --limit 1000 --json tagName,isDraft --jq .[] | select(.isDraft) | .tagName" ]
  [ "${lines[1]}" = "gh release delete v0.2.0 --yes" ]
  [ "${lines[2]}" = "gh release delete v0.3.0 --yes" ]
  [ "${lines[3]}" = "gh release create v0.2.0 --draft --title v0.2.0 --target $HEAD_SHA --generate-notes" ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "with no draft it only creates one" {
  run "$CO/scripts/draft-release.sh"
  [ "$status" -eq 0 ]
  run grep -c '^gh release delete' "$CALLS"
  [ "$output" = "0" ]
  grep -q '^gh release create v0.2.0 --draft' "$CALLS"
}

@test "GITHUB_SHA sets the target" {
  GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 run "$CO/scripts/draft-release.sh"
  [ "$status" -eq 0 ]
  grep -q -- '--target 0123456789abcdef0123456789abcdef01234567 --generate-notes$' "$CALLS"
}

@test "a failing release list stops the script before anything is created" {
  fake gh 'exit 1'
  run "$CO/scripts/draft-release.sh"
  [ "$status" -ne 0 ]
  run grep -c '^gh release create' "$CALLS"
  [ "$output" = "0" ]
}
