#!/usr/bin/env bats
# Tests for scripts/apply-repo-settings.sh with a fake gh.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/.github"
  cp "$REPO_ROOT/scripts/apply-repo-settings.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  cp "$REPO_ROOT/.github/repository.json" "$CO/.github/"
  export OSS_PLATFORM_REPO=octo/repo
  # gh: stdin bodies are saved as body.<call number, from 1>; the label exists unless FAKE_NO_LABEL is set; the
  # immutable-releases read-back answers FAKE_IMMUTABLE (default true)
  fake gh 'n=$(wc -l <"$CALLS"); if [[ " $* " == *" --input - "* ]]; then cat >"$BATS_TEST_TMPDIR/body.$n"; fi
case "$*" in
  "api repos/octo/repo/labels/"*) [[ -z "${FAKE_NO_LABEL:-}" ]] || exit 1 ;;
  "api repos/octo/repo/immutable-releases --jq .enabled") echo "${FAKE_IMMUTABLE:-true}" ;;
esac'
}

apply() {
  "$CO/scripts/apply-repo-settings.sh"
}

@test "settings are applied in dependency order, immutable releases last and read back" {
  run apply
  [ "$status" -eq 0 ]
  run cat "$CALLS"
  [ "${lines[0]}" = "gh api --method PUT repos/octo/repo/vulnerability-alerts --silent" ]
  [ "${lines[1]}" = "gh api --method PUT repos/octo/repo/automated-security-fixes --silent" ]
  [ "${lines[2]}" = "gh api --method PATCH repos/octo/repo --input - --silent" ]
  [ "${lines[3]}" = "gh api --method PUT repos/octo/repo/topics --input - --silent" ]
  [ "${lines[4]}" = "gh api repos/octo/repo/labels/dependencies --silent" ]
  [ "${lines[5]}" = "gh api --method PATCH repos/octo/repo/labels/dependencies --input - --silent" ]
  [ "${lines[6]}" = "gh api --method PUT repos/octo/repo/actions/permissions/workflow --input - --silent" ]
  [ "${lines[7]}" = "gh api --method PUT repos/octo/repo/immutable-releases --silent" ]
  [ "${lines[8]}" = "gh api repos/octo/repo/immutable-releases --jq .enabled" ]
  [ "${#lines[@]}" -eq 9 ]
}

@test "the request bodies come from repository.json" {
  apply
  [ "$(jq -r '.allow_merge_commit' "$BATS_TEST_TMPDIR/body.3")" = "false" ]
  [ "$(jq -r '.squash_merge_commit_message' "$BATS_TEST_TMPDIR/body.3")" = "PR_BODY" ]
  [ "$(jq -r '.names | length' "$BATS_TEST_TMPDIR/body.4")" -eq 10 ]
  [ "$(jq -r '.default_workflow_permissions' "$BATS_TEST_TMPDIR/body.7")" = "read" ]
}

@test "a missing label is created" {
  FAKE_NO_LABEL=1 run apply
  [ "$status" -eq 0 ]
  grep -qx "gh api --method POST repos/octo/repo/labels --input - --silent" "$CALLS"
}

@test "immutable releases that do not read back as enabled fail" {
  FAKE_IMMUTABLE=false run apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"immutable releases read back as enabled=false, expected true"* ]]
}

@test "a setting switched off is deleted" {
  jq '.vulnerability_alerts = false' "$CO/.github/repository.json" >"$BATS_TEST_TMPDIR/x" && mv "$BATS_TEST_TMPDIR/x" "$CO/.github/repository.json"
  run apply
  [ "$status" -eq 0 ]
  grep -qx "gh api --method DELETE repos/octo/repo/vulnerability-alerts --silent" "$CALLS"
}
