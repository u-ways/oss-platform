#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/install-rollouts.sh with a stub kubectl and render: the
# call order (render before any cluster call, server-side apply with our field manager, the five
# CRDs, both Deployments) and the failures it names.

load ../helpers
load fixture

setup() {
  pd_setup
  tree="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$tree"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/versions.env" "$tree/"
  cat >"$tree/scripts/progressive-delivery/render.sh" <<'STUB'
#!/usr/bin/env bash
printf 'render\n' >>"$CALLS"
[[ "${FAKE_RENDER_STATUS:-0}" == 0 ]] || exit "$FAKE_RENDER_STATUS"
printf 'kind: List\n'
STUB
  INSTALL="$tree/scripts/progressive-delivery/install-rollouts.sh"
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  apply*) exit "${FAKE_APPLY_STATUS:-0}" ;;
esac'
}

@test "it renders, applies server-side, waits for the five CRDs and both Deployments" {
  run "$INSTALL"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$CALLS")" = render ]
  grep -q '^kubectl apply --server-side --field-manager=oss-platform -f ' "$CALLS"
  grep -q '^kubectl wait --for=condition=Established --timeout=5s crd/rollouts.argoproj.io crd/analysisruns.argoproj.io crd/analysistemplates.argoproj.io crd/clusteranalysistemplates.argoproj.io crd/experiments.argoproj.io$' "$CALLS"
  grep -q '^kubectl -n argo-rollouts wait --for=condition=Available --timeout=[0-9]*s deployment/argo-rollouts deployment/argo-rollouts-dashboard$' "$CALLS"
  apply_line="$(grep -n '^kubectl apply' "$CALLS" | cut -d: -f1)"
  wait_line="$(grep -n '^kubectl wait' "$CALLS" | cut -d: -f1)"
  ((apply_line < wait_line))
  grep -q "KUBECONFIG=$XDG_STATE_HOME/oss-platform/kubeconfig" "$KUBE_ENV_LOG"
}

@test "a failed render (a checksum mismatch) applies nothing" {
  export FAKE_RENDER_STATUS=1
  run "$INSTALL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot render Argo Rollouts; nothing was applied"* ]]
  run ! grep -q '^kubectl' "$CALLS"
}

@test "a failed apply is named" {
  export FAKE_APPLY_STATUS=1
  run "$INSTALL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"kubectl apply --server-side of Argo Rollouts failed"* ]]
}

@test "another cluster is refused before the apply" {
  fake kubectl 'case "$*" in "config current-context") echo other ;; esac'
  run "$INSTALL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not k3d-oss-platform"* ]]
  run ! grep -q '^kubectl apply' "$CALLS"
}
