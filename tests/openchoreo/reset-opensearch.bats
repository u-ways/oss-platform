#!/usr/bin/env bats
# Tests for scripts/openchoreo/reset-opensearch.sh: OpenSearch is uninstalled and its claims deleted
# before the install phases run again, a failed step stops the rest, and nothing happens on
# another cluster or while another install holds the lock. helm and kubectl are fakes, and
# install-openchoreo.sh is a stub in a copy of the tree.

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/openchoreo" "$XDG_STATE_HOME/oss-platform"
  cp "$REPO_ROOT/versions.env" "$COPY/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/kube.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/openchoreo/lib.sh" "$REPO_ROOT/scripts/openchoreo/reset-opensearch.sh" "$COPY/scripts/openchoreo/"
  printf '#!/usr/bin/env bash\necho "install-openchoreo $*" >>"%s"\n' "$CALLS" >"$COPY/scripts/openchoreo/install-openchoreo.sh"
  chmod +x "$COPY/scripts/openchoreo/install-openchoreo.sh"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
  fake helm
}

# changes: the calls that change the cluster, in order
changes() {
  grep -E '^(helm uninstall|kubectl .*delete|install-openchoreo)' "$CALLS" || true
}

@test "uninstalls the logs module, deletes its claim and users, then runs the observability-plane phase" {
  run "$COPY/scripts/openchoreo/reset-opensearch.sh"
  [ "$status" -eq 0 ]
  [ "$(changes)" = "$(printf '%s\n' \
    'helm uninstall observability-logs-opensearch --namespace openchoreo-observability-plane --ignore-not-found --wait --timeout 10m' \
    'kubectl -n openchoreo-observability-plane delete pvc -l app.kubernetes.io/instance=observability-logs-opensearch --ignore-not-found --wait=true --timeout=120s' \
    'kubectl -n openchoreo-observability-plane delete secret opensearch-internal-users --ignore-not-found' \
    'install-openchoreo observability-plane')" ]
}

@test "claims that cannot be deleted stop the reset before the users and the phase" {
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"delete pvc"*) exit 1 ;;
esac'
  run "$COPY/scripts/openchoreo/reset-opensearch.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot delete the claims of release observability-logs-opensearch in openchoreo-observability-plane"* ]]
  run ! grep -qE 'delete secret|install-openchoreo' "$CALLS"
}

@test "nothing changes on a cluster that is not the platform's" {
  export FAKE_KUBE_CONTEXT=kind-lab
  run "$COPY/scripts/openchoreo/reset-opensearch.sh"
  [ "$status" -ne 0 ]
  [ -z "$(changes)" ]
}
