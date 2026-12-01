#!/usr/bin/env bats
# Tests for scripts/observability/test-observability.sh against a fake cluster: the steps run in
# order, the one admin:admin login comes before Grafana's restart, the idempotency step looks only
# at the layer's pods, and the throwaway objects are removed however the run ends.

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
  run "$REPO_ROOT/scripts/observability/test-observability.sh"
}

@test "the steps report in order" {
  selftest
  names="$(grep -E '^(PASS|FAIL) ' <<<"$output" | sed -E 's/^(PASS|FAIL) ([a-z-]+).*/\2/' | tr '\n' ' ')"
  [ "$names" = "default-password-refused provisioned-dashboard-read-only dashboard-loader scrape-access other-namespace-refused team-visibility idempotent-install provisioning-after-restart " ]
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

@test "the throwaway namespace and dashboard are removed at the end, also after failures" {
  selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL "* ]]
  tail -n 3 "$CALLS" | grep -q 'delete configmap obs-selftest --ignore-not-found'
  tail -n 3 "$CALLS" | grep -q 'delete namespace obs-selftest --ignore-not-found'
}

@test "the idempotency step reads only the layer's pods and passes when they are unchanged" {
  selftest
  [[ "$output" == *"PASS idempotent-install"* ]]
  [ "$(grep -E 'get pods' "$CALLS" | grep -vc -- ' -l ')" -eq 0 ]
}

@test "a failing second install fails the idempotency step" {
  printf '#!/usr/bin/env bash\necho boom >&2\nexit 1\n' >"$OBS_INSTALL"
  selftest
  [[ "$output" == *"FAIL idempotent-install: the second install failed:"* ]]
}

@test "no Grafana Secret stops the run before any change" {
  FAKE_SECRET_MISSING=1 selftest
  [ "$status" -eq 1 ]
  [[ "$output" == *"run \`just install-observability\`"* ]]
  refute grep -q 'obs-selftest' "$CALLS"
}
