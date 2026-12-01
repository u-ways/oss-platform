# shellcheck shell=bash
# Shared set-up for tests/progressive-delivery (sourced after ../helpers by every test file here):
#
#   PD_REAL_CACHE          the contributor's Argo Rollouts manifest cache, read before
#                          common_setup moves HOME
#   pd_setup               common_setup, an instant poll interval, a kubeconfig for the fake
#                          cluster and the real cache through XDG_CACHE_HOME
#   pd_manifests_cached    true when both pinned manifests are in PD_REAL_CACHE; render tests skip
#                          otherwise (check-progressive-delivery fetches them, then re-runs them)
#   pd_tree                copy the files a script reads into $BATS_TEST_TMPDIR/tree and point
#                          OSS_PD_ROOT and OSS_PLATFORM_VERSIONS_FILE at the copy

PD_REAL_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export PD_REAL_CACHE_HOME

pd_setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0 KUBE_WAIT_TIMEOUT=5
  export XDG_CACHE_HOME="$PD_REAL_CACHE_HOME"
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  unset OSS_PD_ROOT ARGO_ROLLOUTS_RELEASES_URL
}

pd_manifests_cached() {
  local version
  version="$(sed -n 's/^ARGO_ROLLOUTS_VERSION=//p' "$REPO_ROOT/versions.env")"
  [[ -f "$PD_REAL_CACHE_HOME/oss-platform/argo-rollouts/$version/install.yaml" &&
    -f "$PD_REAL_CACHE_HOME/oss-platform/argo-rollouts/$version/dashboard-install.yaml" ]]
}

pd_tree() {
  local tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/platform" "$tree/policies"
  cp -R "$REPO_ROOT/platform/progressive-delivery" "$tree/platform/"
  cp -R "$REPO_ROOT/policies/code-coverage" "$REPO_ROOT/policies/vulnerability-scan" "$tree/policies/"
  cp "$REPO_ROOT/versions.env" "$tree/versions.env"
  export OSS_PD_ROOT="$tree" OSS_PLATFORM_VERSIONS_FILE="$tree/versions.env"
}
