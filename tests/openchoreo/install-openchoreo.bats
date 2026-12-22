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
  *"get configmap portal-team-groups"*) exit 0 ;;
  *" -o name"*) echo certificate.cert-manager.io/cluster-gateway-ca ;;
esac'
  fake curl 'printf "{\"issuer\":\"http://thunder.openchoreo.localhost:8180\"}"'
  run drive 'load_versions; TMP_DIR="$(mktemp -d)"; PHASE=control-plane; phase_control_plane'
  [ "$status" -eq 0 ]
  grep -qE '^helm upgrade --install openchoreo-control-plane .*--skip-crds --server-side=false$' "$CALLS"
  seed="$(grep -nx 'kubectl -n openchoreo-control-plane create -f -' "$CALLS" | cut -d: -f1)"
  upgrade="$(grep -n '^helm upgrade --install openchoreo-control-plane ' "$CALLS" | cut -d: -f1)"
  [ "$seed" -lt "$upgrade" ]
  grep -q '"org.yaml": .*openchoreo-users' "$KUBECTL_STDIN_LOG"
  [ "$(grep -c -- '--force-conflicts' "$CALLS")" -eq 1 ]
  grep -q '^kubectl apply --server-side --force-conflicts --field-manager=oss-platform -f -$' "$CALLS"
  grep -q '"name": "cluster-gateway-ca"' "$KUBECTL_STDIN_LOG"
  grep -q 'BEGIN CERTIFICATE' "$KUBECTL_STDIN_LOG"
  grep -q 'kubectl apply --server-side --field-manager=oss-platform -f .*/crds-openchoreo-control-plane/openchoreo-control-plane/crds' "$CALLS"
  grep -q 'kubectl label namespace default openchoreo.dev/control-plane=true --overwrite' "$CALLS"
}

@test "a repeated installation leaves the published portal groups intact" {
  fake kubectl 'case "$*" in
    *"get configmap portal-team-groups"*) echo configmap/portal-team-groups ;;
  esac'
  run drive 'oc_seed_portal_groups'
  [ "$status" -eq 0 ]
  grep -q 'get configmap portal-team-groups' "$CALLS"
  run ! grep -qE ' (create|apply|patch|replace) ' "$CALLS"
}

@test "no other release or manifest is applied with --force-conflicts or --set" {
  run bash -c "grep -vE '^[[:space:]]*#' '$REPO_ROOT/scripts/openchoreo/install-openchoreo.sh' | grep -E -- '--force-conflicts|--set |--reuse-values'"
  [ "$(printf '%s\n' "$output" | grep -c -- '--force-conflicts')" -eq 1 ]
  [[ "$output" != *"--set "* && "$output" != *--reuse-values* ]]
}

# hash_fakes: a logs module whose StatefulSet runs FAKE_IMAGE and no opensearch-internal-users
# Secret yet; `kubectl run` prints a bcrypt hash, or fails with FAKE_RUN_ERROR on stderr
hash_fakes() {
  export FAKE_IMAGE=opensearchproject/opensearch:3.3.0
  fake helm 'printf "apiVersion: apps/v1\nkind: StatefulSet\nspec:\n  template:\n    spec:\n      containers:\n        - name: opensearch\n          image: %s\n" "$FAKE_IMAGE"'
  fake kubectl 'case "$*" in
  "-n openchoreo-observability-plane get secret opensearch-internal-users") exit 1 ;;
  *" run opensearch-hash "*)
    if [[ -n "${FAKE_RUN_ERROR:-}" ]]; then printf "%s\n" "$FAKE_RUN_ERROR" >&2; exit 1; fi
    printf "%s\n" "**************************************************************************" "\$2y\$12\$abcdefghijklmnopqrstuuabcdefghijklmnopqrstuvwxyz01234" ;;
esac'
}

HASH='fetch_chart() { echo /dev/null; }; TMP_DIR="$(mktemp -d)"; PHASE=observability-plane; ensure_opensearch_users'

@test "a hash pod left by an interrupted run is deleted before the next one starts" {
  hash_fakes
  run drive "$HASH"
  [ "$status" -eq 0 ]
  delete="$(grep -n 'kubectl -n openchoreo-observability-plane delete pod opensearch-hash --ignore-not-found --wait=true' "$CALLS" | cut -d: -f1)"
  start="$(grep -n 'kubectl -n openchoreo-observability-plane run opensearch-hash ' "$CALLS" | cut -d: -f1)"
  [ -n "$delete" ] && [ -n "$start" ] && [ "$delete" -lt "$start" ]
  grep -q 'kubectl -n openchoreo-observability-plane delete pod opensearch-hash --ignore-not-found --wait=false' "$CALLS"
  grep -q '"name": "opensearch-internal-users"' "$KUBECTL_STDIN_LOG"
}

@test "a hash pod that cannot run names kubectl's error and is removed" {
  hash_fakes
  export FAKE_RUN_ERROR='Error from server (AlreadyExists): pods "opensearch-hash" already exists'
  run drive "$HASH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"phase observability-plane: cannot compute the OpenSearch admin hash with opensearchproject/opensearch:3.3.0: Error from server (AlreadyExists)"* ]]
  grep -q 'delete pod opensearch-hash --ignore-not-found --wait=false' "$CALLS"
  run ! grep -q 'create -f -' "$CALLS"
}

@test "an existing users Secret is kept and no hash pod runs" {
  hash_fakes
  fake kubectl
  run drive "$HASH"
  [ "$status" -eq 0 ]
  run ! grep -q 'opensearch-hash' "$CALLS"
}

@test "a plane is never applied with an empty or non-certificate agent CA" {
  fake kubectl 'case "$*" in *"get secret cluster-agent-tls"*) printf %s "${FAKE_CA:-}" ;; esac'
  APPLY='PHASE=data-plane; render_plane "$OC_DIR/data-plane/cluster-data-plane.yaml" openchoreo-data-plane | oc_apply -f - >/dev/null || fail "cannot apply ClusterDataPlane default"'
  run drive "$APPLY"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Secret openchoreo-data-plane/cluster-agent-tls has no ca.crt"* ]]
  [[ "$output" == *"phase data-plane: cannot apply ClusterDataPlane default"* ]]
  FAKE_CA="$(printf 'not a certificate' | base64 -w0)"
  export FAKE_CA
  run drive "$APPLY"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Secret openchoreo-data-plane/cluster-agent-tls holds no certificate in ca.crt"* ]]
  run ! grep -q clientCA "$KUBECTL_STDIN_LOG"
}

@test "the data-plane phase waits for the platform's own ProjectReleaseBindings only" {
  run drive 'copy_gateway_ca() { :; }; release() { :; }; wait_for() { :; }
render_plane() { cat "$1"; }
PHASE=data-plane; phase_data_plane'
  [ "$status" -eq 0 ]
  grep -qx 'kubectl -n default wait --for=condition=Ready projectreleasebinding/default-development projectreleasebinding/default-staging projectreleasebinding/default-production projectreleasebinding/smoke-development --timeout=300s' "$CALLS"
  run ! grep -q -- '--all' "$CALLS"
}

@test "OpenBao's NetworkPolicy is applied before OpenBao is installed" {
  printf 'kind: CustomResourceDefinition\nmetadata:\n  name: gateways.gateway.networking.k8s.io\n' >"$BATS_TEST_TMPDIR/gateway-api.yaml"
  run drive 'fetch_gateway_api() { echo "$BATS_TEST_TMPDIR/gateway-api.yaml"; }; wait_for() { :; }
release() { echo "release $1" >>"$CALLS"; }; restart_openbao_if_changed() { :; }
CREDENTIALS=(echo placeholder); TMP_DIR="$(mktemp -d)"; PHASE=prerequisites; phase_prerequisites'
  [ "$status" -eq 0 ]
  policy="$(grep -n 'kubectl apply --server-side --field-manager=oss-platform -f .*/prerequisites/network-policy-openbao.yaml' "$CALLS" | cut -d: -f1)"
  openbao="$(grep -nx 'release openbao' "$CALLS" | cut -d: -f1)"
  [ -n "$policy" ] && [ -n "$openbao" ] && [ "$policy" -lt "$openbao" ]
}
