#!/usr/bin/env bats
# Tests for scripts/observability/promql.sh (design D10 of add-observability) against a fake
# Prometheus behind both transports: every runner outcome, set-level polling, parameters, and no
# credentials in any recorded argument.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_prometheus
  export PROMQL_FILE="$BATS_TEST_TMPDIR/checks.yaml"
  cat >"$PROMQL_FILE" <<'EOF'
version: 1
defaults: {window: 120s, interval: 10s}
params:
  env: production
  team: null
sets:
  basic:
    - {name: one, query: 'sum(up{job="one"})', expect: "== 1"}
    - {name: two, query: 'count(kube_pod_info)', expect: "> 0"}
  hinted:
    - {name: down, query: 'count(up == 0) or vector(0)', expect: "== 0", hint: "list them"}
  params:
    - {name: env-count, query: 'count(kube_namespace_labels{env="{{env}}"})', expect: ">= 1"}
    - {name: team-count, query: 'count(kube_namespace_labels{team="{{team}}"})', expect: ">= 1"}
EOF
}

run_promql() {
  run "$REPO_ROOT/scripts/observability/promql.sh" "$@"
}

@test "a passing set prints one PASS line per check, in file order, and exits 0" {
  answer 'kube_pod_info' 7
  run_promql check basic
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS  one  1" ]
  [ "${lines[1]}" = "PASS  two  7" ]
}

@test "a value outside the expectation fails with the value and the expectation" {
  answer 'job="one"' 0
  OBS_WINDOW=0 run_promql check basic
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "FAIL  one  0  (expected == 1)" ]
  [ "${lines[1]}" = "PASS  two  1" ]
}

@test "no data, an ambiguous result and NaN fail with their reason" {
  answer 'job="one"' none
  answer 'kube_pod_info' many
  OBS_WINDOW=0 run_promql check basic
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "FAIL  one  no data  (expected == 1)" ]
  [ "${lines[1]}" = "FAIL  two  ambiguous result  (expected > 0)" ]
  answer 'up == 0' NaN
  OBS_WINDOW=0 run_promql check hinted
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "FAIL  down  NaN  (expected == 0)" ]
  [ "${lines[1]}" = "      hint: list them" ]
}

@test "a check is polled until it passes" {
  answer 'job="one"' 0,0,1
  OBS_INTERVAL=0 run_promql check basic
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS  one  1" ]
  [ "$(grep -c 'job="one"' "$QUERY_LOG")" -eq 3 ]
  [ "$(grep -c 'kube_pod_info' "$QUERY_LOG")" -eq 1 ]
}

@test "a failing set is polled in rounds and ends within its window plus one interval" {
  answer 'job="one"' 0
  answer 'kube_pod_info' 0
  start=$SECONDS
  OBS_WINDOW=2 OBS_INTERVAL=1 run_promql check basic
  elapsed=$((SECONDS - start))
  [ "$status" -eq 1 ]
  [ "$elapsed" -le 4 ]
  [ "$(grep -c 'job="one"' "$QUERY_LOG")" -ge 2 ]
  [ "$(grep -c 'job="one"' "$QUERY_LOG")" -eq "$(grep -c 'kube_pod_info' "$QUERY_LOG")" ]
}

@test "an unknown set lists the sets and exits 2 without a query" {
  run_promql check nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown set nope; the sets are: basic hinted params"* ]]
  [ ! -s "$QUERY_LOG" ]
  refute grep -q '^curl\|get --raw' "$CALLS"
}

@test "a missing required parameter is named and nothing is queried" {
  run_promql check params
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs the parameter team: pass team=<value>"* ]]
  [ ! -s "$QUERY_LOG" ]
}

@test "the real checks file requires team for the teams set" {
  unset PROMQL_FILE
  run_promql check teams
  [ "$status" -eq 2 ]
  [[ "$output" == *"parameter team"* ]]
}

@test "parameters are substituted: an argument wins over OBS_PARAM_<NAME>, which wins over the file" {
  OBS_PARAM_TEAM=from-env OBS_PARAM_ENV=staging run_promql check params team=from-arg
  [ "$status" -eq 0 ]
  grep -qF 'count(kube_namespace_labels{team="from-arg"})' "$QUERY_LOG"
  grep -qF 'count(kube_namespace_labels{env="staging"})' "$QUERY_LOG"
  refute grep -q 'from-env' "$QUERY_LOG"
  : >"$QUERY_LOG"
  run_promql check params team=payments
  grep -qF 'env="production"' "$QUERY_LOG"
}

@test "an unsafe parameter value or an unknown parameter exits 2 before any query" {
  run_promql check params 'team=a"}) or vector(1'
  [ "$status" -eq 2 ]
  [[ "$output" == *"parameter team has an unsafe value"* ]]
  run_promql check params nope=1
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown parameter nope"* ]]
  [ ! -s "$QUERY_LOG" ]
}

@test "query prints one line per series with its labels and value" {
  answer 'kube_pod_info' many
  run_promql query 'count by (namespace) (kube_pod_info)'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = $'{"namespace":"a"}\t1' ]
  [ "${lines[1]}" = $'{"namespace":"b"}\t2' ]
  grep -qxF 'count by (namespace) (kube_pod_info)' "$QUERY_LOG"
}

@test "a parse error from query is printed and exits 1, through either transport" {
  answer 'sum((' 'error:invalid parameter query: 1:6: parse error: unclosed left parenthesis'
  run_promql query 'sum(('
  [ "$status" -eq 1 ]
  [[ "$output" == *"parse error: unclosed left parenthesis"* ]]
  run_promql query --via apiserver 'sum(('
  [ "$status" -eq 1 ]
  [[ "$output" == *"parse error: unclosed left parenthesis"* ]]
}

@test "the API server transport needs no Grafana credentials" {
  PROMQL_VIA=apiserver run_promql check basic
  [ "$status" -eq 0 ]
  refute grep -q '^curl' "$CALLS"
  refute grep -q 'grafana-admin' "$CALLS"
  grep -q 'get --raw /api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/api/v1/query?query=' "$CALLS"
}

@test "the Grafana transport passes the credentials on stdin and never in an argument" {
  run_promql check basic
  [ "$status" -eq 0 ]
  grep -q "/api/datasources/proxy/uid/prometheus/api/v1/query?query=" "$CALLS"
  grep -qF "user = \"admin:$OBS_TEST_PASSWORD\"" "$CURL_STDIN_LOG"
  refute grep -qF "$OBS_TEST_PASSWORD" "$CALLS"
  [[ "$output" != *"$OBS_TEST_PASSWORD"* ]]
}

@test "list prints the sets and their checks" {
  run_promql list
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "basic" ]
  [ "${lines[1]}" = "  one" ]
}

@test "bad usage exits 2" {
  run_promql
  [ "$status" -eq 2 ]
  run_promql check --via carrier-pigeon basic
  [ "$status" -eq 2 ]
  run_promql query
  [ "$status" -eq 2 ]
}
