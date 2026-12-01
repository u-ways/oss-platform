#!/usr/bin/env bats
# Tests for scripts/foundation/deploy-probe.sh.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
  fake curl 'n=$(cat "$BATS_TEST_TMPDIR/curls" 2>/dev/null || echo 0); echo $((n + 1)) >"$BATS_TEST_TMPDIR/curls"
((n + 1 >= ${FAKE_CURL_OK_AFTER:-1})) || exit 52'
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  load_versions PROBE_IMAGE
}

@test "the image token is replaced from versions.env and the manifest goes to kubectl apply -f -" {
  run "$REPO_ROOT/scripts/foundation/deploy-probe.sh"
  [ "$status" -eq 0 ]
  grep -qx 'kubectl apply --field-manager=oss-platform -f -' "$CALLS"
  grep -qF "image: \"$PROBE_IMAGE\"" "$KUBECTL_STDIN_LOG"
  run ! grep -q '@@PROBE_IMAGE@@' "$KUBECTL_STDIN_LOG"
  grep -q 'nodePort: 30000' "$KUBECTL_STDIN_LOG"
  run ! grep -q 'imagePullSecrets' "$KUBECTL_STDIN_LOG"
}

@test "it waits until the probe is Available" {
  run "$REPO_ROOT/scripts/foundation/deploy-probe.sh"
  [ "$status" -eq 0 ]
  grep -qE '^kubectl -n oss-platform-probe wait --for=condition=Available --timeout=[0-9]+s deployment/probe$' "$CALLS"
}

@test "it applies nothing without a cluster" {
  rm "$XDG_STATE_HOME/oss-platform/kubeconfig"
  run "$REPO_ROOT/scripts/foundation/deploy-probe.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -q '^kubectl apply' "$CALLS"
}

@test "it waits until the probe answers on its host port" {
  export FAKE_CURL_OK_AFTER=3
  run "$REPO_ROOT/scripts/foundation/deploy-probe.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/curls")" -eq 3 ]
  grep -q 'curl -fsS -o /dev/null --max-time 5 http://127.0.0.1:30000/healthz' "$CALLS"
  [[ "$output" == *"answers on 127.0.0.1:30000"* ]]
}
