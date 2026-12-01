#!/usr/bin/env bats
# jq assertions on the rulesets and repository settings kept as code (design D10, D11).

load helpers

setup() {
  common_setup
  MAIN="$REPO_ROOT/.github/rulesets/main.json"
  TAGS="$REPO_ROOT/.github/rulesets/release-tags.json"
}

@test "every ruleset file is named with the Managed: prefix" {
  for file in "$REPO_ROOT"/.github/rulesets/*.json; do
    [[ "$(jq -r .name "$file")" == "Managed: "* ]]
  done
}

@test "main has the branch rules, active, on the default branch" {
  [ "$(jq -r '.target + " " + .enforcement' "$MAIN")" = "branch active" ]
  [ "$(jq -c '.conditions.ref_name.include' "$MAIN")" = '["~DEFAULT_BRANCH"]' ]
  [ "$(jq -r '[.rules[].type] | sort | join(" ")' "$MAIN")" = \
    "deletion non_fast_forward pull_request required_linear_history required_signatures required_status_checks" ]
}

@test "main allows squash merges only and needs no approval" {
  pr='.rules[] | select(.type == "pull_request") | .parameters'
  [ "$(jq -c "$pr.allowed_merge_methods" "$MAIN")" = '["squash"]' ]
  [ "$(jq -r "$pr.required_approving_review_count" "$MAIN")" = "0" ]
  [ "$(jq -r "$pr.require_code_owner_review" "$MAIN")" = "false" ]
}

@test "main requires Result and Security / Result from GitHub Actions, against an up-to-date branch" {
  checks='.rules[] | select(.type == "required_status_checks") | .parameters'
  [ "$(jq -c "[$checks.required_status_checks[] | [.context, .integration_id]]" "$MAIN")" = \
    '[["Result",15368],["Security / Result",15368]]' ]
  [ "$(jq -r "$checks.strict_required_status_checks_policy" "$MAIN")" = "true" ]
}

@test "only the admin role may bypass main, and only through a pull request" {
  [ "$(jq -c '.bypass_actors' "$MAIN")" = '[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"pull_request"}]' ]
}

@test "release tags block deletion, force pushes and updates of v* tags" {
  [ "$(jq -r '.target + " " + .enforcement' "$TAGS")" = "tag active" ]
  [ "$(jq -c '.conditions.ref_name.include' "$TAGS")" = '["refs/tags/v*"]' ]
  [ "$(jq -r '[.rules[].type] | join(" ")' "$TAGS")" = "deletion non_fast_forward update" ]
  [ "$(jq -c '.bypass_actors' "$TAGS")" = '[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]' ]
}
