#!/usr/bin/env bats
# Tests for the runtime-security recipes' entry scripts (tasks 4.6, 5.2, 6.1, 6.2 and 6.6): each
# checks the cluster and exports the pins, then hands over to its implementation with the
# arguments unchanged; show-alerts reads the Falco container's log and formats it with
# falco_alerts.py; uninstall removes the release and the namespaces; the demo refuses to start
# without a terminal.
# covers: scripts/runtime-security/test-runtime-detection.sh
# covers: scripts/runtime-security/verify-runtime-security.sh
# covers: scripts/runtime-security/start-falco-demo.sh
# covers: scripts/runtime-security/show-alerts.sh
# covers: scripts/runtime-security/uninstall-falco.sh

load ../helpers
load fixture

setup() {
  rs_setup
  rs_versions
  fake docker
  fake script
  fake yq
  export FAKE_LOG="$REPO_ROOT/tests/runtime-security/fixtures/falco-log.txt"
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *" logs "*) cat "$FAKE_LOG" ;;
  "get namespace "*) [[ " ${FAKE_NAMESPACES:-} " == *" $3 "* ]] ;;
esac'
}

# fake_python: python3 that records its arguments and the pins it was given
fake_python() {
  fake python3 'printf "python3 %s FALCO_VERSION=%s FALCO_TEST_IMAGE=%s\n" "$*" "$FALCO_VERSION" "$FALCO_TEST_IMAGE" >>"$CALLS.python"'
}

@test "test-runtime-detection and verify-runtime-security hand over to runtime_check.py with the pins exported" {
  fake_python
  for pair in test-runtime-detection:test verify-runtime-security:verify; do
    run "$REPO_ROOT/scripts/runtime-security/${pair%%:*}.sh"
    [ "$status" -eq 0 ]
    tail -1 "$CALLS.python" | grep -qxF "python3 $REPO_ROOT/scripts/runtime-security/runtime_check.py ${pair#*:} FALCO_VERSION=0.0.2 FALCO_TEST_IMAGE=docker.io/library/busybox:0.0.7@sha256:$(rs_hex 2)"
  done
  grep -q '^kubectl get --raw /readyz' "$CALLS"
}

@test "the entry scripts refuse arguments and stop on a missing cluster" {
  fake_python
  for script in test-runtime-detection verify-runtime-security; do
    run "$REPO_ROOT/scripts/runtime-security/$script.sh" extra
    [ "$status" -eq 2 ]
  done
  rm "$XDG_STATE_HOME/oss-platform/kubeconfig"
  run "$REPO_ROOT/scripts/runtime-security/verify-runtime-security.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"just create-cluster"* ]]
  [ ! -e "$CALLS.python" ]
}

@test "start-falco-demo without a terminal stops at once and points to the unattended test" {
  fake_python
  run "$REPO_ROOT/scripts/runtime-security/start-falco-demo.sh" </dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"start-falco-demo needs a terminal; use just test-runtime-detection for unattended runs"* ]]
  [ ! -s "$CALLS" ]
  [ ! -e "$CALLS.python" ]
}

@test "start-falco-demo with a terminal hands over to the demo" {
  command -v script >/dev/null || skip "util-linux script is not installed"
  fake_python
  rm "$BATS_TEST_TMPDIR/bin/script"
  run script -qec "$REPO_ROOT/scripts/runtime-security/start-falco-demo.sh" /dev/null
  grep -q "runtime_check.py demo FALCO_VERSION=0.0.2" "$CALLS.python"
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

@test "show-alerts refuses a bad window, namespace or scope" {
  for args in "ten" "10m Bad_NS" "10m - host" "1m a b c"; do
    # shellcheck disable=SC2086 # split on purpose
    run "$REPO_ROOT/scripts/runtime-security/show-alerts.sh" $args
    [ "$status" -eq 2 ] || { echo "$args: $status"; false; }
  done
  run ! grep -q logs "$CALLS"
}

@test "uninstall removes the release, then falco-test and falco-system" {
  export FAKE_NAMESPACES="falco-test falco-system"
  fake helm
  run "$REPO_ROOT/scripts/runtime-security/uninstall-falco.sh"
  [ "$status" -eq 0 ]
  grep -qxF "helm uninstall falco --namespace falco-system --wait --timeout 300s" "$CALLS"
  [ "$(grep '^kubectl delete namespace' "$CALLS" | cut -d' ' -f4)" = "$(printf 'falco-test\nfalco-system')" ]
}

@test "uninstall with nothing installed changes nothing" {
  export FAKE_HELM_STATUS=1
  fake helm
  run "$REPO_ROOT/scripts/runtime-security/uninstall-falco.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no release falco in falco-system"* ]]
  run ! grep -qE '^helm uninstall|^kubectl delete' "$CALLS"
}
