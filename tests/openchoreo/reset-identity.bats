#!/usr/bin/env bats
# Tests for scripts/openchoreo/reset-identity.sh: ThunderID is uninstalled and its claims deleted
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
  cp "$REPO_ROOT/scripts/openchoreo/lib.sh" "$REPO_ROOT/scripts/openchoreo/reset-identity.sh" "$COPY/scripts/openchoreo/"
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

@test "uninstalls thunder and deletes its claims, then runs the identity and control-plane phases" {
  run "$COPY/scripts/openchoreo/reset-identity.sh"
  [ "$status" -eq 0 ]
  [ "$(changes)" = "$(printf '%s\n' \
    'helm uninstall thunder --namespace thunder --ignore-not-found --wait --timeout 5m' \
    'kubectl -n thunder delete pvc -l app.kubernetes.io/instance=thunder --ignore-not-found --wait=true --timeout=120s' \
    'install-openchoreo identity control-plane')" ]
}

@test "a failed uninstall stops before the claims are deleted and the phases run" {
  export FAKE_HELM_STATUS=1
  run "$COPY/scripts/openchoreo/reset-identity.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot uninstall release thunder from thunder within 5m"* ]]
  [ "$(changes)" = 'helm uninstall thunder --namespace thunder --ignore-not-found --wait --timeout 5m' ]
}

@test "nothing changes on a cluster that is not the platform's" {
  export FAKE_KUBE_CONTEXT=kind-lab
  run "$COPY/scripts/openchoreo/reset-identity.sh"
  [ "$status" -ne 0 ]
  [ -z "$(changes)" ]
}

@test "nothing changes while another install holds the lock" {
  exec 7>"$XDG_STATE_HOME/oss-platform/install-openchoreo.lock"
  flock -n 7
  run "$COPY/scripts/openchoreo/reset-identity.sh"
  exec 7>&-
  [ "$status" -ne 0 ]
  [[ "$output" == *"another install-openchoreo or reset is running"* ]]
  [ -z "$(changes)" ]
}

@test "arguments are refused" {
  run "$COPY/scripts/openchoreo/reset-identity.sh" now
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: reset-identity.sh"* ]]
  [ -z "$(changes)" ]
}
