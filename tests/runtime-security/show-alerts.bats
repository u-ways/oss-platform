#!/usr/bin/env bats
# Tests for scripts/runtime-security/show-alerts.sh (task 5.2): it reads the Falco container's log
# for the window and formats it with falco_alerts.py; it filters by namespace and scope and refuses
# bad arguments before reading anything.
# covers: scripts/runtime-security/show-alerts.sh

load ../helpers
load fixture

setup() {
  rs_recipe_setup
}

@test "show-alerts reads ten minutes of the Falco container's log and prints the committed expected lines" {
  run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat "$REPO_ROOT/tests/runtime-security/fixtures/expected-pods.tsv")" ]
  grep -qxF "kubectl -n falco-system logs -l app.kubernetes.io/name=falco,app.kubernetes.io/instance=falco -c falco --since=10m --tail=-1 --max-log-requests=10" "$CALLS"
}

@test "show-alerts filters by namespace and scope" {
  run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh" 15m falco-test
  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -eq 3 ]
  [[ "$output" != *team-a* ]]
  grep -q -- '--since=15m' "$CALLS"
  run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh" 5m - all
  [[ "$output" == *"Fixture node rule"$'\t'"-/-"* ]]
  run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh" 5m nowhere
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "show-alerts escapes control characters an attacker put in a command line" {
  export FAKE_LOG="$BATS_TEST_TMPDIR/log.txt"
  jq -cn '{time: "2099-12-02T02:00:01Z", priority: "Warning", rule: "Root process in workload container",
    output_fields: {"k8s.ns.name": "team-a", "k8s.pod.name": "p", "proc.cmdline": "miner \u001b[1A\u001b[2K\u001b]0;pwned\u0007"}}' >"$FAKE_LOG"
  run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'team-a/p'$'\t''miner \x1b[1A\x1b[2K\x1b]0;pwned\x07' ]]
  [[ "$output" != *$'\e'* && "$output" != *$'\a'* ]]
}

@test "show-alerts refuses a bad window, namespace or scope" {
  for args in "ten" "10m Bad_NS" "10m - host" "1m a b c"; do
    # shellcheck disable=SC2086 # split on purpose
    run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh" $args
    [ "$status" -eq 2 ] || { echo "$args: $status"; false; }
  done
  run ! grep -q logs "$CALLS"
}
