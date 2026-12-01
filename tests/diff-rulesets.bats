#!/usr/bin/env bats
# Tests for scripts/diff-rulesets.sh with a fake gh that serves rulesets from files.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  GH="$BATS_TEST_TMPDIR/gh"
  mkdir -p "$CO/scripts/lib" "$CO/.github" "$GH"
  cp "$REPO_ROOT/scripts/diff-rulesets.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  cp -R "$REPO_ROOT/.github/rulesets" "$CO/.github/"
  export OSS_PLATFORM_REPO=octo/repo
  export FAKE_RULESETS='[{"id":11,"name":"Managed: main"},{"id":13,"name":"Managed: release tags"}]'
  # GitHub's copies: the files plus fields and defaults GitHub adds
  jq '. + {id: 11, source: "octo/repo"} | .rules |= map(if .type == "pull_request" then .parameters += {automatic_copilot_code_review_enabled: false} else . end)' \
    "$CO/.github/rulesets/main.json" >"$GH/11.json"
  jq '. + {id: 13}' "$CO/.github/rulesets/release-tags.json" >"$GH/13.json"
  fake gh 'case "$*" in
  *rule-suites*) printf "%s" "${FAKE_SUITES:-[]}" ;;
  "api --paginate "*) printf "%s" "$FAKE_RULESETS" ;;
  "api repos/octo/repo/rulesets/"*) cat "$BATS_TEST_TMPDIR/gh/${2##*/}.json" ;;
esac'
}

diff_rulesets() {
  "$CO/scripts/diff-rulesets.sh"
}

@test "equal content and no bypass exit 0" {
  run diff_rulesets
  [ "$status" -eq 0 ]
  [[ "$output" == *"no drift, and no bypass on main in the last week"* ]]
}

@test "required signatures turned off on GitHub is printed and fails" {
  jq '.rules |= map(select(.type != "required_signatures"))' "$GH/11.json" >"$GH/x" && mv "$GH/x" "$GH/11.json"
  run diff_rulesets
  [ "$status" -eq 1 ]
  [ "$output" = "Managed: main: rules.required_signatures: file=present github=missing" ]
}

@test "a changed parameter prints both values" {
  jq '.rules |= map(if .type == "pull_request" then .parameters.allowed_merge_methods = ["merge", "squash"] else . end)' "$GH/11.json" >"$GH/x" && mv "$GH/x" "$GH/11.json"
  run diff_rulesets
  [ "$status" -eq 1 ]
  [ "$output" = 'Managed: main: rules.pull_request.parameters.allowed_merge_methods: file=["squash"] github=["merge","squash"]' ]
}

@test "enforcement, bypass actors and extra rules on GitHub are drift" {
  jq '.enforcement = "evaluate" | .bypass_actors[0].bypass_mode = "always" | .rules += [{"type": "creation"}]' "$GH/11.json" >"$GH/x" && mv "$GH/x" "$GH/11.json"
  run diff_rulesets
  [ "$status" -eq 1 ]
  [[ "$output" == *'Managed: main: enforcement: file="active" github="evaluate"'* ]]
  [[ "$output" == *'Managed: main: bypass_actors: file=[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"pull_request"}]'* ]]
  [[ "$output" == *"Managed: main: rules.creation: file=missing github=present"* ]]
}

@test "a managed ruleset missing on GitHub fails" {
  export FAKE_RULESETS='[{"id":11,"name":"Managed: main"}]'
  run diff_rulesets
  [ "$status" -eq 1 ]
  [ "$output" = "Managed: release tags: missing on GitHub (run just apply-rulesets)" ]
}

@test "a bypass on main prints the actor, time and commit and fails" {
  export FAKE_SUITES='[{"id":1,"actor_name":"u-ways","pushed_at":"2026-12-01T03:00:00Z","after_sha":"abc123","result":"bypass"}]'
  run diff_rulesets
  [ "$status" -eq 1 ]
  [ "$output" = "bypass: u-ways 2026-12-01T03:00:00Z abc123" ]
  grep -q 'rule-suites?ref=refs/heads/main&rule_suite_result=bypass&time_period=week' "$CALLS"
}
