#!/usr/bin/env bats
# Tests for scripts/observability/test-observability.sh against a fake cluster whose throwaway
# objects behave like a real cluster's (fixtures/fake-cluster.bash): every step passes on a healthy
# cluster, each FAKE_* switch fails exactly its step, the one admin:admin login comes before
# Grafana's restart, the idempotency step looks only at the layer's pods, and the throwaway objects
# are removed however the run ends.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_cluster
  answer 'up == 0' 0
  answer 'stack' 1
  export OBS_SELFTEST_SECONDS=0 OBS_WINDOW=0
  printf '#!/usr/bin/env bash\necho installed\n' >"$BATS_TEST_TMPDIR/install.sh"
  chmod +x "$BATS_TEST_TMPDIR/install.sh"
  export OBS_INSTALL="$BATS_TEST_TMPDIR/install.sh"
}

selftest() {
  : >"$CALLS"
  run "$REPO_ROOT/scripts/observability/test-observability.sh"
}

line_of() {
  grep -nE -- "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

@test "a healthy cluster passes every step, in order" {
  selftest
  [ "$status" -eq 0 ]
  names="$(grep -E '^(PASS|FAIL) ' <<<"$output" | sed -E 's/^(PASS|FAIL) ([a-z-]+).*/\2/' | tr '\n' ' ')"
  [ "$names" = "default-password-refused provisioned-dashboard-read-only dashboard-loader scrape-access other-namespace-refused team-visibility idempotent-install provisioning-after-restart selftest-target-removed " ]
  [[ "$output" == *"9 passed, 0 failed"* ]]
}

@test "admin:admin is sent exactly once, before Grafana is restarted" {
  selftest
  [ "$(grep -c 'stdin user = "admin:admin"' "$CALLS")" -eq 1 ]
  [ "$(grep -c 'admin:admin' "$CURL_STDIN_LOG")" -eq 1 ]
  login="$(grep -n 'stdin user = "admin:admin"' "$CALLS" | cut -d: -f1)"
  restart="$(grep -n 'delete pod -l app.kubernetes.io/name=grafana' "$CALLS" | cut -d: -f1)"
  [ -n "$restart" ]
  [ "$login" -lt "$restart" ]
  [[ "$output" == *"PASS default-password-refused"* ]]
  [[ "$output" == *"PASS provisioned-dashboard-read-only"* ]]
  [[ "$output" == *"PASS provisioning-after-restart"* ]]
}

@test "the loader's negative case starts only after the monitoring copy is gone" {
  selftest
  [[ "$output" == *"PASS dashboard-loader"* ]]
  removed="$(line_of '^kubectl -n monitoring delete configmap obs-selftest$')"
  other="$(line_of '^kubectl -n obs-selftest apply -f -$')"
  [ -n "$removed" ] && [ -n "$other" ]
  [ "$removed" -lt "$other" ]
  # the 404 after the deletion is read before the copy in obs-selftest is applied
  sed -n "${removed},${other}p" "$CALLS" | grep -q '/api/dashboards/uid/obs-selftest'
}

@test "a loader that also reads obs-selftest fails dashboard-loader" {
  FAKE_LOADER_ALL=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL dashboard-loader: a labelled ConfigMap in obs-selftest was loaded; only monitoring and falco-system may ship dashboards"* ]]
}

@test "a blocked target fails the platform set, then the scrape-access policy admits it" {
  selftest
  [[ "$output" == *"PASS scrape-access"* ]]
  ready="$(line_of 'wait --for=condition=Ready pod/obs-selftest')"
  policy="$(line_of 'apply -f .*/scrape-access-networkpolicy\.yaml$')"
  [ -n "$ready" ] && [ -n "$policy" ]
  [ "$ready" -lt "$policy" ]
}

@test "a target the scrape-access policy does not admit fails scrape-access" {
  FAKE_SCRAPE_BLOCKED=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL scrape-access: the target stayed at up 0 for 0s after the scrape-access policy"* ]]
}

@test "a probe pod that reaches Prometheus or Grafana fails other-namespace-refused" {
  FAKE_PROBE_REACHED=prometheus selftest
  [[ "$output" == *"FAIL other-namespace-refused: a pod in obs-selftest reached Prometheus; only openchoreo-observability-plane, monitoring and argo-rollouts may"* ]]
  FAKE_PROBE_REACHED=grafana selftest
  [[ "$output" == *"FAIL other-namespace-refused: a pod in obs-selftest reached Grafana; only the platform Prometheus and the tunnel may"* ]]
  grep -qF 'command: [curl, -sS, -m, "5", "http://grafana.monitoring.svc.cluster.local/api/health"]' "$KUBECTL_STDIN_LOG"
}

@test "the idempotency step reads only the layer's pods; another layer's restarted pod does not fail it" {
  selftest
  [[ "$output" == *"PASS idempotent-install"* ]]
  [ "$(grep -E 'get pods' "$CALLS" | grep -vc -- ' -l ')" -eq 0 ]
}

@test "a replaced or restarted layer pod fails the idempotency step" {
  FAKE_LAYER_POD_CHANGE=uid selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL idempotent-install: long-running pods were replaced or restarted:"* ]]
  [[ "$output" == *"> monitoring/grafana-1 u-gf-new 0"* ]]
  FAKE_LAYER_POD_CHANGE=restart selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL idempotent-install: long-running pods were replaced or restarted:"* ]]
  [[ "$output" == *"> monitoring/grafana-1 u-gf 1"* ]]
}

@test "a failing second install fails the idempotency step" {
  printf '#!/usr/bin/env bash\necho boom >&2\nexit 1\n' >"$OBS_INSTALL"
  selftest
  [[ "$output" == *"FAIL idempotent-install: the second install failed:"* ]]
}

@test "the self-test target is gone once its namespace is deleted" {
  selftest
  [[ "$output" == *"PASS selftest-target-removed"* ]]
  deleted="$(line_of '^kubectl delete namespace obs-selftest --ignore-not-found --wait=true --timeout=0s$')"
  [ -n "$deleted" ]
  sed -n "${deleted},\$p" "$CALLS" | grep -q 'api/v1/query?query=count_over_time'
  FAKE_TARGET_STAYS=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL selftest-target-removed: Prometheus still scraped the target with job obs-selftest/obs-selftest 0s after the namespace was deleted"* ]]
}

@test "the throwaway namespace and dashboard are removed at the end, also after a failure" {
  FAKE_LOADER_ALL=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL dashboard-loader"* ]]
  tail -n 2 "$CALLS" | grep -q 'delete configmap obs-selftest --ignore-not-found'
  tail -n 2 "$CALLS" | grep -q 'delete namespace obs-selftest --ignore-not-found'
}

@test "no Grafana Secret stops the run before any change" {
  FAKE_SECRET_MISSING=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"run \`just install-observability\`"* ]]
  refute grep -q 'obs-selftest' "$CALLS"
}
