#!/usr/bin/env bats
# Tests for scripts/observability/verify-observability.sh against a fake cluster with a healthy
# layer (fixtures/fake-cluster.bash): PASS, FAIL and SKIP per item, the fallback to the API server
# transport, and no password but the Secret's in any request.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_cluster
  answer 'up == 0' 0
  answer 'stack' 1
  export OBS_WINDOW=0
}

verify() {
  run "$REPO_ROOT/scripts/observability/verify-observability.sh" "$@"
}

@test "a healthy layer passes every item and exits 0" {
  verify
  [ "$status" -eq 0 ]
  [ "$(grep -c '^PASS ' <<<"$output")" -eq 15 ]
  [[ "$output" == *"15 passed, 0 failed"* ]]
  refute grep -q 'NOTE' <<<"$output"
}

@test "without the Gatekeeper constraints API the audit item is SKIP" {
  FAKE_GATEKEEPER=absent verify guardrail-audit guardrail-fit
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP guardrail-audit: the Gatekeeper constraints API is not installed"* ]]
  [[ "$output" == *"PASS guardrail-fit"* ]]
}

@test "a Gatekeeper violation that names a layer object fails the audit" {
  FAKE_GATEKEEPER='{"kind":"Pod","namespace":"openchoreo-observability-plane","name":"prometheus-openchoreo-observability-0","message":"runs as root"}' \
    verify guardrail-audit
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL guardrail-audit: Gatekeeper reports objects of this layer: root-prevention: Pod/openchoreo-observability-plane/prometheus-openchoreo-observability-0"* ]]
}

@test "a second Prometheus stack fails module-release" {
  FAKE_EXTRA_RELEASE='{"name":"monitoring","namespace":"monitoring","chart":"kube-prometheus-stack-79.0.0","status":"deployed"}' verify module-release
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL module-release: a second Prometheus stack is installed: monitoring/monitoring (kube-prometheus-stack-79.0.0)"* ]]
}

@test "the CRD version is compared with the operator tag without its leading v" {
  verify crds
  [ "$status" -eq 0 ]
  FAKE_CRD_VERSION=v0.94.1 verify crds
  [ "$status" -eq 1 ]
  [[ "$output" == *"not at operator version 0.94.1"* ]]
}

@test "a module Service made NodePort fails objects-and-exposure" {
  FAKE_MODULE_NODEPORT=openchoreo-observability-prometheus verify objects-and-exposure
  [ "$status" -eq 1 ]
  [[ "$output" == *"Service openchoreo-observability-plane/openchoreo-observability-prometheus is NodePort"* ]]
}

@test "a LoadBalancer Service in monitoring fails objects-and-exposure" {
  FAKE_LB_SERVICE=grafana-public verify objects-and-exposure
  [ "$status" -eq 1 ]
  [[ "$output" == *"monitoring has a LoadBalancer Service: service/grafana-public"* ]]
}

@test "an HTTPRoute lookup that fails is reported, not read as none" {
  FAKE_NO_HTTPROUTES=1 verify objects-and-exposure
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot list httproutes.gateway.networking.k8s.io in monitoring: error: the server doesn't have a resource type"* ]]
}

@test "a container without a memory limit fails memory-limits" {
  FAKE_NO_LIMITS=1 verify memory-limits
  [ "$status" -eq 1 ]
  [[ "$output" == *"prometheus-openchoreo-observability-0 container config-reloader"* ]]
}

@test "a root container of the layer fails guardrail-fit; another layer's root pod is never read" {
  FAKE_LAYER_ROOT=1 verify guardrail-fit
  [ "$status" -eq 1 ]
  [[ "$output" == *"containers that may run as root: openchoreo-observability-plane/prometheus-openchoreo-observability-0 container prometheus"* ]]
  [ "$(grep -E 'get pods( |$)' "$CALLS" | grep -vc -- '-l ')" -eq 0 ]
}

@test "with Grafana down its items fail and the PromQL item runs through the API server" {
  # Grafana scaled to zero has no scrape target, so grafana-scraped has no data
  answer 'job="grafana"' none
  FAKE_GRAFANA_DOWN=1 verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL grafana-health"* ]]
  [[ "$output" == *"FAIL grafana-login"* ]]
  [[ "$output" == *"FAIL datasource"* ]]
  [[ "$output" == *"FAIL dashboards"* ]]
  [[ "$output" == *"FAIL workloads-ready: deployment monitoring/grafana has /0 available replicas"* ]]
  [[ "$output" == *"NOTE promql-platform: through the API server"* ]]
  [[ "$output" == *"FAIL promql-platform: through apiserver: FAIL  grafana-scraped  "* ]]
  # every other platform check passes
  [ "$(grep 'through apiserver: FAIL' <<<"$output" | grep -vc 'grafana-scraped')" -eq 0 ]
  [[ "$output" == *"PASS module-release"* && "$output" == *"PASS adapter"* ]]
  grep -q 'get --raw /api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/api/v1/query' "$CALLS"
}

@test "no request to Grafana carries a password other than the Secret's" {
  verify
  [ "$status" -eq 0 ]
  [ -s "$CURL_STDIN_LOG" ]
  [ "$(sort -u "$CURL_STDIN_LOG")" = "user = \"admin:$OBS_TEST_PASSWORD\"" ]
  [ "$(grep -v '^stdin ' "$CALLS" | grep -cF "$OBS_TEST_PASSWORD")" -eq 0 ]
  grep -q '^curl .*/api/search$' "$CALLS"
}

@test "dashboard queries skip non-Prometheus targets and name the dashboard, panel and ConfigMap namespace" {
  export FAKE_EXTRA_DASHBOARD='{"uid":"falco-events","title":"Falco","templating":{"list":[]},"panels":[{"title":"Logs","datasource":{"type":"loki","uid":"loki"},"targets":[{"expr":"{app=\"falco\"} |= \"sum((\""}]},{"title":"Events by rule","targets":[{"expr":"sum by (rule) (falco_events_total[$__rate_interval]"}]}]}'
  FAKE_BAD_QUERY='falco_events_total' verify dashboard-queries
  [ "$status" -eq 1 ]
  [[ "$output" == *'dashboard falco-events, panel "Events by rule" (ConfigMap in falco-system): parse error in falco_events_total'* ]]
  refute grep -q 'app="falco"' "$QUERY_LOG"
  grep -qF 'falco_events_total[5m]' "$QUERY_LOG"
}

@test "an unknown item is refused" {
  verify nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown item 'nope'"* ]]
}
