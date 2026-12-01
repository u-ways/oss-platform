#!/usr/bin/env bats
# Tests for scripts/observability/verify-promql.sh: it runs one set through the runner, and an
# unknown set or a missing parameter exits 2 before the cluster is touched.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_prometheus
}

@test "a set runs through the runner and its PASS lines are printed" {
  answer 'up == 0' 0
  OBS_WINDOW=0 run "$REPO_ROOT/scripts/observability/verify-promql.sh" platform
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS  prometheus-up  1" ]
  [ "${#lines[@]}" -eq "$(yq '.sets.platform | length' "$REPO_ROOT/platform/observability/promql-checks.yaml")" ]
}

@test "an unknown set exits 2 and lists the sets, with no cluster call" {
  run "$REPO_ROOT/scripts/observability/verify-promql.sh" nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"the sets are: platform rollouts production teams"* ]]
  refute grep -q '^kubectl' "$CALLS"
}

@test "teams needs team=<name>, and passes with it" {
  run "$REPO_ROOT/scripts/observability/verify-promql.sh" teams
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs the parameter team"* ]]
  run "$REPO_ROOT/scripts/observability/verify-promql.sh" teams team=payments
  [ "$status" -eq 0 ]
  grep -qF 'label_oss_platform_dev_team="payments"' "$QUERY_LOG"
}

@test "no set prints the usage and the sets" {
  run "$REPO_ROOT/scripts/observability/verify-promql.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: verify-promql.sh SET"* && "$output" == *"production"* ]]
}
