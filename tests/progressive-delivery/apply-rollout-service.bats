#!/usr/bin/env bats
# Tests for apply-rollout-service and install-progressive-delivery with a fake kubectl: the order
# (agent role, analysis, PodMonitor, then the type after a server-side dry run), and a webhook
# rejection that leaves the type unapplied.
# covers: scripts/progressive-delivery/apply-rollout-service.sh
# covers: scripts/progressive-delivery/install-progressive-delivery.sh

load ../helpers
load fixture

setup() {
  pd_setup
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *--dry-run=server*) [[ -z "${FAKE_REJECT:-}" ]] || { echo "admission webhook denied the request: invalid CEL"; exit 1; } ;;
  *"get clustercomponenttype rollout-service"*) exit "${FAKE_TYPE_MISSING:-0}" ;;
esac'
  S="$REPO_ROOT/scripts/progressive-delivery"
  D="$REPO_ROOT/platform/progressive-delivery"
}

@test "it applies the role, analysis and monitor, dry-runs the type, then applies it" {
  run "$S/apply-rollout-service.sh"
  [ "$status" -eq 0 ]
  applies="$(grep ' apply ' "$CALLS")"
  [ "$(sed -n 1p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $D/openchoreo/cluster-agent-rbac.yaml" ]
  [ "$(sed -n 2p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $D/analysis/success-rate.yaml" ]
  [ "$(sed -n 3p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $D/monitoring/podmonitor.yaml" ]
  [ "$(sed -n 4p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform --dry-run=server -f $D/component-types/rollout-service.yaml" ]
  [ "$(sed -n 5p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $D/component-types/rollout-service.yaml" ]
}

@test "a type the webhook rejects is not applied" {
  FAKE_REJECT=1 run "$S/apply-rollout-service.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the OpenChoreo webhook rejects platform/progressive-delivery/component-types/rollout-service.yaml"* ]]
  [ "$(grep -c 'component-types/rollout-service.yaml' "$CALLS")" -eq 1 ]
}

@test "install-progressive-delivery installs Argo Rollouts, then applies the rollout-service objects" {
  tree="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$tree"
  cp -R "$REPO_ROOT/scripts" "$tree/"
  for s in install-rollouts apply-rollout-service; do
    printf '#!/usr/bin/env bash\necho %s >>"$CALLS"\n' "$s" >"$tree/scripts/progressive-delivery/$s.sh"
  done
  run "$tree/scripts/progressive-delivery/install-progressive-delivery.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'install-rollouts\napply-rollout-service')" ]
}
