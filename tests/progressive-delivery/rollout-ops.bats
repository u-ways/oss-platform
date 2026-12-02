#!/usr/bin/env bats
# Tests for get-rollout, promote-rollout and abort-rollout (design D8 of add-progressive-delivery)
# with a fake kubectl and plugin: the plugin runs on the single production Rollout, with the
# platform's kubeconfig and context, and an ambiguous or missing Rollout stops before it.
# covers: scripts/progressive-delivery/get-rollout.sh
# covers: scripts/progressive-delivery/promote-rollout.sh
# covers: scripts/progressive-delivery/abort-rollout.sh

load ../helpers
load fixture

setup() {
  pd_setup
  export FAKE_ROLLOUTS='dp-default-rollout-drill-production-1a2b3c4d rollout-drill-production-0e4cb8f1\n'
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get rollouts.argoproj.io -A"*) printf "%b" "$FAKE_ROLLOUTS" ;;
esac'
  fake kubectl-argo-rollouts
  S="$REPO_ROOT/scripts/progressive-delivery"
}

@test "get-rollout shows the Rollout found by its labels" {
  run "$S/get-rollout.sh" rollout-drill
  [ "$status" -eq 0 ]
  grep -qx 'kubectl-argo-rollouts --context k3d-oss-platform -n dp-default-rollout-drill-production-1a2b3c4d get rollout rollout-drill-production-0e4cb8f1' "$CALLS"
}

@test "promote-rollout promotes one step, or every step with --full" {
  run "$S/promote-rollout.sh" rollout-drill
  [ "$status" -eq 0 ]
  grep -qx 'kubectl-argo-rollouts --context k3d-oss-platform -n dp-default-rollout-drill-production-1a2b3c4d promote rollout-drill-production-0e4cb8f1' "$CALLS"
  run "$S/promote-rollout.sh" rollout-drill default --full
  [ "$status" -eq 0 ]
  grep -qx 'kubectl-argo-rollouts .* promote rollout-drill-production-0e4cb8f1 --full' "$CALLS"
  run "$S/promote-rollout.sh" rollout-drill --skip
  [ "$status" -eq 2 ]
}

@test "abort-rollout aborts the Rollout of the named OpenChoreo namespace" {
  run "$S/abort-rollout.sh" api team-a
  [ "$status" -eq 0 ]
  grep -q -- '-l openchoreo.dev/component=api,openchoreo.dev/namespace=team-a,openchoreo.dev/environment=production' "$CALLS"
  grep -q ' abort rollout-drill-production-0e4cb8f1$' "$CALLS"
}

@test "no Rollout, or two, stop before the plugin runs and list what was found" {
  export FAKE_ROLLOUTS=''
  run "$S/abort-rollout.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"no production Rollout for component rollout-drill"* ]]
  export FAKE_ROLLOUTS='ns-a r\nns-b r\n'
  run "$S/promote-rollout.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"several production Rollouts"*"ns-a r"*"ns-b r"* ]]
  run ! grep -q '^kubectl-argo-rollouts' "$CALLS"
}

@test "usage errors" {
  run "$S/get-rollout.sh"
  [ "$status" -eq 2 ]
  run "$S/abort-rollout.sh" a b c
  [ "$status" -eq 2 ]
}
