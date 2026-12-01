#!/usr/bin/env bash
# Install the OpenChoreo core on the platform cluster, in order and idempotently (design D2 and
# "Install phases" of add-openchoreo-core). Every chart archive and the Gateway API manifest
# are checked against versions.env before use; every values file and manifest comes from
# platform/openchoreo/; generated credentials reach the cluster only on stdin or through 0600
# files.
#
# Usage: scripts/openchoreo/install-openchoreo.sh [phase…]   (default: every phase, in order)
# Phases: credentials prerequisites identity control-plane defaults data-plane
#   observability-plane. Named phases still run in that order.
# Output: "==> <phase>" per phase and the tools' own progress on stderr; a timeout names the
#   phase and the object it waited for.
# Exit codes: 0 every phase succeeded; 1 a phase failed (later phases do not run), the cluster
#   is not the platform cluster, or another install holds the lock.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

PHASES=(credentials prerequisites identity control-plane defaults data-plane observability-plane)
PHASE=""
CP_NS=openchoreo-control-plane
DP_NS=openchoreo-data-plane
OP_NS=openchoreo-observability-plane
CREDENTIALS=(python3 "$ROOT/scripts/openchoreo/credentials.py")
TMP_DIR=""
# The one-off pod that hashes the OpenSearch admin password, while it may exist; the EXIT trap
# deletes it, also after Ctrl+C or a dropped ssh session.
HASH_POD=""

cleanup() {
  if [[ -n "$HASH_POD" ]]; then
    kubectl -n "$OP_NS" delete pod "$HASH_POD" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  fi
  if [[ -n "$TMP_DIR" ]]; then rm -rf "$TMP_DIR"; fi
}
trap cleanup EXIT

fail() {
  die "phase $PHASE: $*"
}

# wait_for <seconds> <description> <kubectl args…>: poll until the object in the kubectl args
# exists (get), then `kubectl wait` with the rest of the time; fail naming the description.
# The args are those of `kubectl wait` without --timeout: [-n ns] <condition> <object>.
wait_for() {
  local seconds=$1 what=$2 deadline left
  shift 2
  deadline=$((SECONDS + seconds))
  local get=() arg
  for arg in "$@"; do
    [[ "$arg" == --for=* ]] || get+=("$arg")
  done
  until [[ -n "$(kubectl get "${get[@]}" -o name 2>/dev/null)" ]]; do
    ((SECONDS < deadline)) || fail "timed out after ${seconds}s waiting for $what to appear"
    sleep "$KUBE_POLL_INTERVAL"
  done
  left=$((deadline - SECONDS))
  ((left > 0)) || left=1
  kubectl wait "$@" --timeout="${left}s" >/dev/null ||
    fail "timed out after ${seconds}s waiting for $what"
}

# wait_url <seconds> <url> [expected issuer]: poll until the URL answers 200 (and, for a
# discovery document, names the issuer)
wait_url() {
  local seconds=$1 url=$2 issuer=${3:-} deadline body
  deadline=$((SECONDS + seconds))
  while :; do
    if body="$(curl -fsS --max-time 5 "$url" 2>/dev/null)"; then
      if [[ -z "$issuer" ]] || [[ "$(jq -r '.issuer // empty' <<<"$body" 2>/dev/null)" == "$issuer" ]]; then
        return 0
      fi
    fi
    ((SECONDS < deadline)) || fail "timed out after ${seconds}s waiting for $url${issuer:+ to name issuer $issuer}"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

# release <release> <timeout> [helm args…]: helm upgrade --install from the verified archive
# with our values file; no --set, no --reuse-values
release() {
  local name=$1 timeout=$2 archive
  shift 2
  archive="$(fetch_chart "$name")"
  oc_release "$name"
  local args=(upgrade --install "$name" "$archive" --namespace "$REL_NAMESPACE" --create-namespace
    --wait --timeout "$timeout")
  if [[ "$REL_VALUES" != - ]]; then args+=(--values "$OC_DIR/$REL_VALUES"); fi
  log "    helm release $name ($REL_CHART $REL_VERSION) in $REL_NAMESPACE"
  helm "${args[@]}" "$@" >/dev/null || fail "helm release $name did not become ready within $timeout"
}

# apply_chart_crds <release>: apply the chart's crds/ server-side (Helm never upgrades them)
apply_chart_crds() {
  local name=$1 archive dir
  archive="$(fetch_chart "$name")"
  oc_release "$name"
  dir="$TMP_DIR/crds-$name"
  mkdir -p "$dir"
  tar -xzf "$archive" -C "$dir" "$REL_CHART/crds"
  oc_apply -f "$dir/$REL_CHART/crds" >/dev/null || fail "cannot apply the CRDs of $name"
}

# copy_gateway_ca <namespace>: the control plane's cluster-gateway CA for a plane's agent
copy_gateway_ca() {
  local ns=$1 ca
  ensure_namespace "$ns"
  ca="$(kubectl -n "$CP_NS" get configmap cluster-gateway-ca -o 'jsonpath={.data.ca\.crt}')" ||
    fail "cannot read ConfigMap $CP_NS/cluster-gateway-ca"
  [[ "$ca" == *"BEGIN CERTIFICATE"* ]] || fail "ConfigMap $CP_NS/cluster-gateway-ca holds no certificate yet"
  jq -n --arg ns "$ns" --arg ca "$ca" \
    '{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "cluster-gateway-ca", namespace: $ns,
      labels: {"app.kubernetes.io/managed-by": "oss-platform"}}, data: {"ca.crt": $ca}}' |
    oc_apply -f - >/dev/null || fail "cannot copy the cluster-gateway CA into $ns"
}

# render_plane <template> <namespace of the agent> [--without-observability]: the plane
# manifest with the agent's CA filled in, on stdout. It runs on the left of a pipe, where
# errexit is off, so it returns non-zero itself when the CA is missing.
render_plane() {
  local template=$1 ns=$2 ca expr='.spec.clusterAgent.clientCA.value = strenv(AGENT_CA)'
  ca="$(oc_ca_bundle "$ns" cluster-agent-tls)" || return 1
  [[ "$ca" == *"BEGIN CERTIFICATE"* ]] || {
    log "error: Secret $ns/cluster-agent-tls holds no certificate in ca.crt"
    return 1
  }
  if [[ "${3:-}" == --without-observability ]]; then expr+=' | del(.spec.observabilityPlaneRef)'; fi
  AGENT_CA="$ca" yq "$expr" "$template"
}

phase_credentials() {
  "${CREDENTIALS[@]}" ensure >&2 || fail "the credentials tool failed"
}

phase_prerequisites() {
  local file crds=() token values
  file="$(fetch_gateway_api)"
  oc_apply -f "$file" >/dev/null || fail "cannot apply the Gateway API manifest"
  mapfile -t crds < <(yq -r 'select(.kind == "CustomResourceDefinition") | "crd/" + .metadata.name' "$file")
  wait_for 60 "the Gateway API CRDs to be Established" --for=condition=Established "${crds[@]}"

  release cert-manager 5m
  release external-secrets 5m
  release kgateway-crds 5m
  release kgateway 5m
  wait_for 120 "GatewayClass kgateway to be Accepted" --for=condition=Accepted gatewayclass/kgateway

  # The dev root token from the source Secret, through a 0600 file removed on exit (D7).
  values="$TMP_DIR/openbao-root-token.yaml"
  token="$("${CREDENTIALS[@]}" get openbao-root-token)" || fail "cannot read the OpenBao root token"
  (
    umask 077
    printf 'server:\n  dev:\n    devRootToken: "%s"\n' "$token" >"$values"
  )
  token=""
  # Before OpenBao starts: only External Secrets may reach its API (D7).
  ensure_namespace openbao
  oc_apply -f "$OC_DIR/prerequisites/network-policy-openbao.yaml" >/dev/null ||
    fail "cannot apply NetworkPolicy openbao/openbao-api-from-external-secrets"
  release openbao 5m --values "$values"
  rm -f "$values"
  restart_openbao_if_changed
  wait_for 120 "pod openbao/openbao-0 to be Ready" -n openbao --for=condition=Ready pod/openbao-0
  oc_apply -f "$OC_DIR/prerequisites/cluster-secret-store.yaml" >/dev/null ||
    fail "cannot apply the ClusterSecretStore"
  wait_for 120 "ClusterSecretStore default to be Ready" --for=condition=Ready clustersecretstore/default
}

# The StatefulSet uses OnDelete, and Kubernetes never advances currentRevision for it, so the
# pod is compared with updateRevision (D7): an unchanged template restarts nothing.
restart_openbao_if_changed() {
  local want have
  want="$(kubectl -n openbao get statefulset openbao -o 'jsonpath={.status.updateRevision}')" ||
    fail "cannot read StatefulSet openbao/openbao"
  have="$(kubectl -n openbao get pod openbao-0 -o 'jsonpath={.metadata.labels.controller-revision-hash}' 2>/dev/null)" || have=""
  if [[ -n "$want" && -n "$have" && "$have" != "$want" ]]; then
    log "    the OpenBao pod template changed ($have -> $want): replacing openbao-0"
    kubectl -n openbao delete pod openbao-0 --wait=true >/dev/null || fail "cannot replace pod openbao/openbao-0"
  fi
}

phase_identity() {
  local status
  release thunder 10m
  wait_for 300 "the ThunderID Deployment to be Available" -n thunder \
    --for=condition=Available deployment -l app.kubernetes.io/name=thunderid
  status="$(helm status thunder --namespace thunder -o json | jq -r '.info.status')" || status=""
  [[ "$status" == deployed ]] || fail "release thunder is '$status', not deployed"
}

phase_control_plane() {
  local ca
  apply_chart_crds openchoreo-control-plane
  # Helm 4 applies server-side by default; this release stays client-side so that its next
  # upgrade leaves the CA copied below alone (D2).
  release openchoreo-control-plane 10m --skip-crds --server-side=false
  kubectl -n "$CP_NS" wait --for=condition=Available deployment --all --timeout=300s >/dev/null ||
    fail "timed out after 300s waiting for the Deployments in $CP_NS"
  wait_for 120 "Certificate $CP_NS/cluster-gateway-ca to be Ready" -n "$CP_NS" \
    --for=condition=Ready certificate/cluster-gateway-ca
  ca="$(oc_ca_bundle "$CP_NS" cluster-gateway-ca)"
  # The layer's only forced apply: the chart owns a placeholder in the same key.
  jq -n --arg ns "$CP_NS" --arg ca "$ca" \
    '{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "cluster-gateway-ca", namespace: $ns},
      data: {"ca.crt": $ca}}' |
    kubectl apply --server-side --force-conflicts --field-manager=oss-platform -f - >/dev/null ||
    fail "cannot copy the cluster-gateway CA into ConfigMap $CP_NS/cluster-gateway-ca"
  oc_apply -f "$OC_DIR/control-plane/authz-automation.yaml" >/dev/null ||
    fail "cannot apply ClusterAuthzRoleBinding oss-platform-automation-admin"
  kubectl label namespace default openchoreo.dev/control-plane=true --overwrite >/dev/null ||
    fail "cannot label namespace default"
  wait_url 120 http://openchoreo.localhost:8180/
  wait_url 120 http://api.openchoreo.localhost:8180/health
  wait_url 120 http://thunder.openchoreo.localhost:8180/.well-known/openid-configuration \
    http://thunder.openchoreo.localhost:8180
}

phase_defaults() {
  oc_apply -k "$OC_DIR/defaults" >/dev/null || fail "cannot apply the default resources"
}

phase_data_plane() {
  local without=() bindings=()
  copy_gateway_ca "$DP_NS"
  release openchoreo-data-plane 5m
  wait_for 120 "Certificate $DP_NS/cluster-agent-dataplane-tls to be Ready" -n "$DP_NS" \
    --for=condition=Ready certificate/cluster-agent-dataplane-tls
  kubectl get clusterobservabilityplane default >/dev/null 2>&1 || without=(--without-observability)
  render_plane "$OC_DIR/data-plane/cluster-data-plane.yaml" "$DP_NS" "${without[@]}" | oc_apply -f - >/dev/null ||
    fail "cannot apply ClusterDataPlane default"
  wait_for 180 "ClusterDataPlane default to connect" \
    '--for=jsonpath={.status.agentConnection.connected}=true' clusterdataplane/default
  # Only the platform's own bindings: a tenant's binding that cannot become Ready must not stop
  # the platform from converging (the defaults check reports it).
  mapfile -t bindings < <(yq -N -r 'select(.kind == "ProjectReleaseBinding") | "projectreleasebinding/" + .metadata.name' \
    "$OC_DIR/defaults/projects.yaml")
  ((${#bindings[@]} > 0)) || fail "platform/openchoreo/defaults/projects.yaml holds no ProjectReleaseBinding"
  kubectl -n default wait --for=condition=Ready "${bindings[@]}" --timeout=300s >/dev/null ||
    fail "timed out after 300s waiting for the ProjectReleaseBindings ${bindings[*]#*/} in default to be Ready"
}

# OpenSearch's image installs demo users with published passwords unless it is given its own
# internal users (spike 1.10, D5). This Secret holds only admin, with a bcrypt hash of the
# generated password computed by hash.sh of the very image the logs module runs, in a one-off
# pod that reads the password from the derived Secret. Create-only: the security index is
# initialised from it on OpenSearch's first start, and the password never changes.
ensure_opensearch_users() {
  local archive image hash overrides err
  if kubectl -n "$OP_NS" get secret opensearch-internal-users >/dev/null 2>&1; then
    return 0
  fi
  archive="$(fetch_chart observability-logs-opensearch)"
  image="$(helm template observability-logs-opensearch "$archive" --namespace "$OP_NS" \
    --values "$OC_DIR/observability-plane/values-logs-opensearch.yaml" |
    yq -r 'select(.kind == "StatefulSet") | .spec.template.spec.containers[] | select(.name == "opensearch") | .image')"
  [[ -n "$image" && "$image" != *$'\n'* ]] || fail "cannot find the OpenSearch image in the logs module"
  overrides="$(jq -cn --arg image "$image" '{spec: {restartPolicy: "Never", automountServiceAccountToken: false,
    securityContext: {runAsNonRoot: true, runAsUser: 1000},
    containers: [{name: "hash", image: $image,
      command: ["/usr/share/opensearch/plugins/opensearch-security/tools/hash.sh", "-env", "OPENSEARCH_PASSWORD"],
      env: [{name: "OPENSEARCH_PASSWORD", valueFrom: {secretKeyRef: {name: "opensearch-admin-credentials", key: "password"}}}],
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}}]}}')"
  # A pod left by an interrupted run (kubectl's --rm does not survive a signal) would make
  # `kubectl run` fail with AlreadyExists, so it goes first; the EXIT trap removes this one.
  kubectl -n "$OP_NS" delete pod opensearch-hash --ignore-not-found --wait=true >/dev/null ||
    fail "cannot delete the pod $OP_NS/opensearch-hash left by an earlier run"
  HASH_POD=opensearch-hash
  err="$TMP_DIR/opensearch-hash.err"
  # shellcheck disable=SC2016 # a literal bcrypt prefix
  hash="$(kubectl -n "$OP_NS" run opensearch-hash --image="$image" --restart=Never --rm -i --quiet \
    --pod-running-timeout=5m --overrides="$overrides" 2>"$err" | grep -E '^\$2[aby]\$[0-9]{2}\$' | tail -n1)" || hash=""
  kubectl -n "$OP_NS" delete pod opensearch-hash --ignore-not-found --wait=false >/dev/null 2>&1 || true
  HASH_POD=""
  [[ -n "$hash" ]] ||
    fail "cannot compute the OpenSearch admin hash with $image: $(sed -n '/[^[:space:]]/{p;q;}' "$err" 2>/dev/null)"
  jq -n --arg ns "$OP_NS" --arg hash "$hash" '{apiVersion: "v1", kind: "Secret", type: "Opaque",
    metadata: {name: "opensearch-internal-users", namespace: $ns,
      labels: {"app.kubernetes.io/managed-by": "oss-platform"},
      annotations: {"oss-platform.dev/derived-from": "oss-platform-system/openchoreo-credentials"}},
    data: {"internal_users.yml": ([
      "_meta:", "  type: \"internalusers\"", "  config_version: 2",
      "admin:", "  hash: \"" + $hash + "\"", "  reserved: true",
      "  backend_roles:", "    - \"admin\"", "  description: \"Admin user\"", ""] | join("\n") | @base64)}}' |
    kubectl create -f - >/dev/null || fail "cannot create Secret $OP_NS/opensearch-internal-users"
}

phase_observability_plane() {
  copy_gateway_ca "$OP_NS"
  apply_chart_crds openchoreo-observability-plane
  release openchoreo-observability-plane 25m --skip-crds
  ensure_opensearch_users
  release observability-logs-opensearch 15m
  release observability-traces-opensearch 15m
  release observability-events-otel-collector 15m
  wait_for 120 "Certificate $OP_NS/cluster-agent-observabilityplane-tls to be Ready" -n "$OP_NS" \
    --for=condition=Ready certificate/cluster-agent-observabilityplane-tls
  render_plane "$OC_DIR/observability-plane/cluster-observability-plane.yaml" "$OP_NS" | oc_apply -f - >/dev/null ||
    fail "cannot apply ClusterObservabilityPlane default"
  wait_for 180 "ClusterObservabilityPlane default to connect" \
    '--for=jsonpath={.status.agentConnection.connected}=true' clusterobservabilityplane/default
  if kubectl get clusterdataplane default >/dev/null 2>&1; then
    render_plane "$OC_DIR/data-plane/cluster-data-plane.yaml" "$DP_NS" | oc_apply -f - >/dev/null ||
      fail "cannot link ClusterDataPlane default to the observability plane"
    wait_for 180 "ClusterDataPlane default to stay connected after the link" \
      '--for=jsonpath={.status.agentConnection.connected}=true' clusterdataplane/default
  fi
  wait_url 120 http://observer.openchoreo.localhost:11080/health
}

main() {
  local requested=("$@") phase started
  for phase in "${requested[@]}"; do
    [[ " ${PHASES[*]} " == *" $phase "* ]] || die "unknown phase '$phase' (phases: ${PHASES[*]})"
  done
  ((${#requested[@]} > 0)) || requested=("${PHASES[@]}")

  load_versions OPENCHOREO_VERSION GATEWAY_CRDS_VERSION GATEWAY_CRDS_SHA256
  require_cmd kubectl helm jq yq curl python3 tar sha256sum
  require_cluster
  mkdir -p "$OSS_STATE_DIR"
  exec 8>"$OSS_STATE_DIR/install-openchoreo.lock"
  flock -n 8 || die "another install-openchoreo is running on this machine"
  TMP_DIR="$(mktemp -d)"

  for phase in "${PHASES[@]}"; do
    [[ " ${requested[*]} " == *" $phase "* ]] || continue
    PHASE=$phase
    started=$SECONDS
    log "==> $phase"
    "phase_${phase//-/_}"
    log "    $phase done in $((SECONDS - started))s"
  done
}

# Tests source this file to drive one phase or check at a time.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
