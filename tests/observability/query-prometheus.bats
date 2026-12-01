#!/usr/bin/env bats
# Tests for scripts/observability/query-prometheus.sh: one instant query, one line per series, and
# Prometheus's error with exit 1.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_prometheus
}

@test "it prints one line per series" {
  answer 'kube_pod_info' many
  run "$REPO_ROOT/scripts/observability/query-prometheus.sh" 'count by (namespace) (kube_pod_info)'
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == *'"namespace":"a"'* ]]
}

@test "an invalid expression prints the parse error and exits 1" {
  answer 'sum((' 'error:1:6: parse error: unclosed left parenthesis'
  run "$REPO_ROOT/scripts/observability/query-prometheus.sh" 'sum(('
  [ "$status" -eq 1 ]
  [[ "$output" == *"parse error: unclosed left parenthesis"* ]]
}

@test "it takes exactly one expression" {
  run "$REPO_ROOT/scripts/observability/query-prometheus.sh"
  [ "$status" -eq 2 ]
  run "$REPO_ROOT/scripts/observability/query-prometheus.sh" up up
  [ "$status" -eq 2 ]
}
