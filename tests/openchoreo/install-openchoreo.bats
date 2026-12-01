#!/usr/bin/env bats
# Tests for scripts/openchoreo/install-openchoreo.sh. The script is sourced, so a test can
# replace phases or drive one phase against fake kubectl, helm and curl.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
  fake helm
  for cmd in curl python3 tar; do
    if ! command -v "$cmd" >/dev/null; then fake "$cmd"; fi
  done
}

# drive <bash source>: source the install script, then run the source
drive() {
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/openchoreo/install-openchoreo.sh"
'"$1"
}

# record_phases: replace every phase with one that logs its name
RECORD='for p in "${PHASES[@]}"; do eval "phase_${p//-/_}() { echo ran-'"'"'$p'"'"'; }"; done
require_cmd() { :; }
'

@test "phases run in the fixed order whatever order they are named in" {
  run drive "$RECORD"'main observability-plane credentials data-plane'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep '^ran-')" = "$(printf 'ran-credentials\nran-data-plane\nran-observability-plane')" ]
}

@test "with no names every phase runs once, in order" {
  run drive "$RECORD"'main'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep '^ran-' | tr '\n' ' ')" = "ran-credentials ran-prerequisites ran-identity ran-control-plane ran-defaults ran-data-plane ran-observability-plane " ]
  [[ "$output" == *"==> control-plane"* ]]
}

@test "one named phase runs alone" {
  run drive "$RECORD"'main data-plane'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep '^ran-')" = ran-data-plane ]
}

@test "a failing phase stops the later ones" {
  run drive "$RECORD"'phase_identity() { echo ran-identity; return 1; }
main'
  [ "$status" -ne 0 ]
  [[ "$output" == *ran-prerequisites* && "$output" == *ran-identity* ]]
  [[ "$output" != *ran-control-plane* ]]
}

@test "an unknown phase is refused before anything runs" {
  run drive "$RECORD"'main credentials nonesuch'
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown phase 'nonesuch'"* ]]
  [[ "$output" != *ran-* ]]
}

@test "the install stops before any change when the cluster is not the platform's" {
  export FAKE_KUBE_CONTEXT=kind-lab
  run drive "$RECORD"'main'
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just create-cluster`'* ]]
  [[ "$output" != *ran-* ]]
}

@test "a readiness timeout names the phase and the object" {
  fake kubectl 'case "$*" in *" -o name"*) exit 0 ;; *) exit 0 ;; esac'
  run drive 'PHASE=prerequisites; wait_for 0 "GatewayClass kgateway to be Accepted" --for=condition=Accepted gatewayclass/kgateway'
  [ "$status" -ne 0 ]
  [[ "$output" == *"phase prerequisites: timed out after 0s waiting for GatewayClass kgateway to be Accepted to appear"* ]]
}

# A fake kubectl for the OpenBao restart rule: FAKE_UPDATE is the StatefulSet's updateRevision,
# FAKE_CURRENT its currentRevision, FAKE_POD the pod's controller-revision-hash.
openbao_kubectl() {
  fake kubectl 'case "$*" in
  *"get statefulset openbao -o jsonpath={.status.updateRevision}"*) printf %s "$FAKE_UPDATE" ;;
  *"get statefulset openbao -o jsonpath={.status.currentRevision}"*) printf %s "$FAKE_CURRENT" ;;
  *"get pod openbao-0 -o jsonpath={.metadata.labels.controller-revision-hash}"*) printf %s "$FAKE_POD" ;;
esac'
}

@test "OpenBao is not restarted when its pod runs the update revision, whatever currentRevision says" {
  openbao_kubectl
  export FAKE_UPDATE=openbao-6cdf8b4ddd FAKE_CURRENT=openbao-88b4fddd4 FAKE_POD=openbao-6cdf8b4ddd
  run drive 'PHASE=prerequisites; restart_openbao_if_changed'
  [ "$status" -eq 0 ]
  run ! grep -q 'delete pod openbao-0' "$CALLS"
}

@test "OpenBao is restarted once its pod template changed" {
  openbao_kubectl
  export FAKE_UPDATE=openbao-6cdf8b4ddd FAKE_CURRENT=openbao-88b4fddd4 FAKE_POD=openbao-88b4fddd4
  run drive 'PHASE=prerequisites; restart_openbao_if_changed'
  [ "$status" -eq 0 ]
  grep -q 'kubectl -n openbao delete pod openbao-0 --wait=true' "$CALLS"
  [[ "$output" == *"replacing openbao-0"* ]]
}

@test "the control-plane release is client-side, and the CA copy is the layer's only forced apply" {
  # A chart archive with a crds/ folder whose checksum the test pins.
  mkdir -p "$BATS_TEST_TMPDIR/chart/openchoreo-control-plane/crds"
  printf 'kind: CustomResourceDefinition\n' >"$BATS_TEST_TMPDIR/chart/openchoreo-control-plane/crds/crd.yaml"
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  mkdir -p "$OSS_CHART_CACHE"
  tar -czf "$OSS_CHART_CACHE/openchoreo-control-plane-1.3.3.tgz" -C "$BATS_TEST_TMPDIR/chart" openchoreo-control-plane
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  sed "s/^OPENCHOREO_CP_CHART_SHA256=.*/OPENCHOREO_CP_CHART_SHA256=$(sha256sum "$OSS_CHART_CACHE/openchoreo-control-plane-1.3.3.tgz" | cut -d' ' -f1)/" \
    "$REPO_ROOT/versions.env" >"$OSS_PLATFORM_VERSIONS_FILE"
  fake kubectl 'case "$*" in
  *"get secret cluster-gateway-ca"*) printf %s "$(printf -- "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n" | base64 -w0)" ;;
  *" -o name"*) echo certificate.cert-manager.io/cluster-gateway-ca ;;
esac'
  fake curl 'printf "{\"issuer\":\"http://thunder.openchoreo.localhost:8180\"}"'
  run drive 'load_versions; TMP_DIR="$(mktemp -d)"; PHASE=control-plane; phase_control_plane'
  [ "$status" -eq 0 ]
  grep -qE '^helm upgrade --install openchoreo-control-plane .*--skip-crds --server-side=false$' "$CALLS"
  [ "$(grep -c -- '--force-conflicts' "$CALLS")" -eq 1 ]
  grep -q '^kubectl apply --server-side --force-conflicts --field-manager=oss-platform -f -$' "$CALLS"
  grep -q '"name": "cluster-gateway-ca"' "$KUBECTL_STDIN_LOG"
  grep -q 'BEGIN CERTIFICATE' "$KUBECTL_STDIN_LOG"
  grep -q 'kubectl apply --server-side --field-manager=oss-platform -f .*/crds-openchoreo-control-plane/openchoreo-control-plane/crds' "$CALLS"
  grep -q 'kubectl label namespace default openchoreo.dev/control-plane=true --overwrite' "$CALLS"
}

@test "no other release or manifest is applied with --force-conflicts or --set" {
  run bash -c "grep -vE '^[[:space:]]*#' '$REPO_ROOT/scripts/openchoreo/install-openchoreo.sh' | grep -E -- '--force-conflicts|--set |--reuse-values'"
  [ "$(printf '%s\n' "$output" | grep -c -- '--force-conflicts')" -eq 1 ]
  [[ "$output" != *"--set "* && "$output" != *--reuse-values* ]]
}
