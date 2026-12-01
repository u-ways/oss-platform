#!/usr/bin/env bats
# Tests for scripts/merge-pr.sh with a fake gh. No path may reach gh pr merge unless every
# required check is green on the head commit.

load helpers

SHA=1111111111111111111111111111111111111111

setup() {
  common_setup
  export OSS_PLATFORM_REPO=octo/repo
  export FAKE_PR='{"state":"OPEN","isDraft":false,"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","baseRefName":"main"}'
  export FAKE_RULES='[{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Result","integration_id":15368},{"context":"Security / Result","integration_id":15368}]}}]'
  runs '[
    {"name":"Check","status":"completed","conclusion":"success","app":{"id":15368}},
    {"name":"Result","status":"completed","conclusion":"success","app":{"id":15368}},
    {"name":"Security / Result","status":"completed","conclusion":"success","app":{"id":15368}}]'
  fake gh 'case "$*" in
  "pr view"*) printf "%s" "$FAKE_PR" ;;
  "api repos/octo/repo/rules/branches/main") printf "%s" "$FAKE_RULES" ;;
  "api --paginate repos/octo/repo/commits/"*) printf "%s" "$FAKE_RUNS" ;;
esac'
}

# runs <json array>: the check runs on the head commit
runs() {
  export FAKE_RUNS="{\"total_count\":0,\"check_runs\":$1}"
}

merge() {
  "$REPO_ROOT/scripts/merge-pr.sh" "$@"
}

no_merge() {
  run ! grep -q '^gh pr merge' "$CALLS"
}

@test "all green squash-merges with auto-merge bound to the head commit" {
  run merge 12
  [ "$status" -eq 0 ]
  run tail -n1 "$CALLS"
  [ "$output" = "gh pr merge 12 --repo octo/repo --squash --auto --match-head-commit $SHA" ]
}

@test "a failed required check is named with the commit, and nothing is merged" {
  runs '[{"name":"Result","status":"completed","conclusion":"failure","app":{"id":15368}},
         {"name":"Security / Result","status":"completed","conclusion":"success","app":{"id":15368}}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check Result concluded failure on $SHA"* ]]
  [[ "$output" == *"refusing to merge pull request #12"* ]]
  no_merge
}

@test "a missing required check refuses" {
  runs '[{"name":"Result","status":"completed","conclusion":"success","app":{"id":15368}}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check Security / Result has no run on $SHA"* ]]
  no_merge
}

@test "a pending required check refuses" {
  runs '[{"name":"Result","status":"in_progress","conclusion":null,"app":{"id":15368}},
         {"name":"Security / Result","status":"completed","conclusion":"success","app":{"id":15368}}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check Result is still in_progress on $SHA"* ]]
  no_merge
}

@test "a required check from another app does not count" {
  runs '[{"name":"Result","status":"completed","conclusion":"success","app":{"id":999}},
         {"name":"Security / Result","status":"completed","conclusion":"success","app":{"id":15368}}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check Result has no run on $SHA"* ]]
  no_merge
}

@test "any other failed check run refuses" {
  runs '[{"name":"Result","status":"completed","conclusion":"success","app":{"id":15368}},
         {"name":"Security / Result","status":"completed","conclusion":"success","app":{"id":15368}},
         {"name":"Scorecard","status":"completed","conclusion":"timed_out","app":{"id":15368}}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"check Scorecard concluded timed_out on $SHA"* ]]
  no_merge
}

@test "a draft or closed pull request refuses" {
  export FAKE_PR='{"state":"OPEN","isDraft":true,"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","baseRefName":"main"}'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"pull request #12 is a draft"* ]]
  export FAKE_PR='{"state":"CLOSED","isDraft":false,"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","baseRefName":"main"}'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"pull request #12 is CLOSED, not open"* ]]
  no_merge
}

@test "no required checks on the base branch refuses" {
  export FAKE_RULES='[{"type":"deletion"}]'
  run merge 12
  [ "$status" -eq 1 ]
  [[ "$output" == *"main has no required status checks on GitHub"* ]]
  no_merge
}

@test "a branch behind main is updated and the run exits 75" {
  export FAKE_PR='{"state":"OPEN","isDraft":false,"headRefOid":"'$SHA'","mergeStateStatus":"BEHIND","baseRefName":"main"}'
  run merge 12
  [ "$status" -eq 75 ]
  [[ "$output" == *"branch updated; re-run once the checks pass"* ]]
  grep -qx "gh pr update-branch 12 --repo octo/repo" "$CALLS"
  no_merge
}

@test "the argument must be a pull request number" {
  run merge abc
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: merge-pr.sh <pull request number>"* ]]
  [ ! -f "$CALLS" ]
}
