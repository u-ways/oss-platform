#!/usr/bin/env bats
# jq assertions on the rulesets and repository settings kept as code (design D10, D11).

load helpers

setup() {
  common_setup
  MAIN="$REPO_ROOT/.github/rulesets/main.json"
  TAGS="$REPO_ROOT/.github/rulesets/release-tags.json"
  SETTINGS="$REPO_ROOT/.github/repository.json"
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

@test "the repository allows squash merges only, titled and described by the pull request" {
  repo='.repository'
  [ "$(jq -r "[$repo.allow_squash_merge, $repo.allow_merge_commit, $repo.allow_rebase_merge] | map(tostring) | join(\" \")" "$SETTINGS")" = "true false false" ]
  [ "$(jq -r "$repo.squash_merge_commit_title + \" \" + $repo.squash_merge_commit_message" "$SETTINGS")" = "PR_TITLE PR_BODY" ]
  [ "$(jq -r "$repo.allow_auto_merge" "$SETTINGS")" = "true" ]
  [ "$(jq -r "$repo.delete_branch_on_merge" "$SETTINGS")" = "true" ]
}

@test "the workflow token is read-only and cannot approve pull requests" {
  [ "$(jq -c '.actions_workflow_permissions' "$SETTINGS")" = '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}' ]
}

@test "secret scanning with push protection, Dependabot alerts and fixes, and immutable releases are on" {
  [ "$(jq -r '.repository.security_and_analysis.secret_scanning.status' "$SETTINGS")" = "enabled" ]
  [ "$(jq -r '.repository.security_and_analysis.secret_scanning_push_protection.status' "$SETTINGS")" = "enabled" ]
  [ "$(jq -r '[.vulnerability_alerts, .automated_security_fixes, .immutable_releases] | map(tostring) | join(" ")' "$SETTINGS")" = "true true true" ]
}

@test "the dependencies label that Dependabot and the release notes use is managed" {
  [ "$(jq -r '.labels[].name' "$SETTINGS")" = "dependencies" ]
}
