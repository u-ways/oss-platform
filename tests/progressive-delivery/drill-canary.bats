#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/drill-canary.sh: it checks its arguments and the cluster,
# then starts drill.py with the dedicated kubeconfig, whatever KUBECONFIG the caller exported.

load ../helpers
load fixture

setup() {
  pd_setup
  fake kubectl
  fake kubectl-argo-rollouts
  fake python3 'printf "python3 KUBECONFIG=%s\n" "$KUBECONFIG" >>"$CALLS"'
}

@test "it runs drill.py with the platform's kubeconfig and the arguments" {
  KUBECONFIG=/home/other/.kube/config run "$REPO_ROOT/scripts/progressive-delivery/drill-canary.sh" capstone-api team-a
  [ "$status" -eq 0 ]
  grep -q "^python3 -B $REPO_ROOT/scripts/progressive-delivery/drill.py capstone-api team-a$" "$CALLS"
  grep -q "^python3 KUBECONFIG=$XDG_STATE_HOME/oss-platform/kubeconfig$" "$CALLS"
}

@test "arguments must be at most two DNS labels" {
  run "$REPO_ROOT/scripts/progressive-delivery/drill-canary.sh" a b c
  [ "$status" -eq 2 ]
  run "$REPO_ROOT/scripts/progressive-delivery/drill-canary.sh" "Bad Name"
  [ "$status" -eq 2 ]
  run ! grep -q '^python3' "$CALLS"
}

@test "another cluster is refused before the drill starts" {
  export FAKE_KUBE_CONTEXT=other
  run "$REPO_ROOT/scripts/progressive-delivery/drill-canary.sh"
  [ "$status" -eq 1 ]
  run ! grep -q '^python3' "$CALLS"
}
