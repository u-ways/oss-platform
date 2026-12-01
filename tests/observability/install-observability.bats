#!/usr/bin/env bats
# Tests for scripts/observability/install-observability.sh against fake helm and kubectl: the
# charts are verified before any cluster call, the steps and waits run in order with their
# timeouts, a StatefulSet the operator never creates is named, the digests reach Helm as bare hex,
# and no secret value appears in the output or in any argument.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_cluster
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  printf 'module archive\n' >"$BATS_TEST_TMPDIR/module.tgz"
  printf 'grafana archive\n' >"$BATS_TEST_TMPDIR/grafana.tgz"
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cat >"$OSS_PLATFORM_VERSIONS_FILE" <<EOF2
OBSERVABILITY_METRICS_CHART=oci://registry.example.test/charts/observability-metrics-prometheus
OBSERVABILITY_METRICS_VERSION=0.8.0
OBSERVABILITY_METRICS_CHART_SHA256=$(sha256sum "$BATS_TEST_TMPDIR/module.tgz" | cut -d' ' -f1)
GRAFANA_CHART=oci://registry.example.test/charts/grafana
GRAFANA_CHART_VERSION=14.6.1
GRAFANA_CHART_SHA256=$(sha256sum "$BATS_TEST_TMPDIR/grafana.tgz" | cut -d' ' -f1)
GRAFANA_VERSION=13.3.2
GRAFANA_IMAGE_DIGEST=sha256:$(printf 'a%.0s' {1..64})
GRAFANA_SIDECAR_VERSION=2.14.3
GRAFANA_SIDECAR_IMAGE_DIGEST=sha256:$(printf 'b%.0s' {1..64})
EOF2
  fake helm '
case "$1" in
  pull)
    dest=""; repo=$2; version=""
    while (($#)); do case "$1" in --destination) dest=$2 ;; --version) version=$2 ;; esac; shift; done
    cp "$BATS_TEST_TMPDIR/${repo##*/charts/}.tgz" "$dest/${repo##*/}-$version.tgz" 2>/dev/null ||
      cp "$BATS_TEST_TMPDIR/module.tgz" "$dest/${repo##*/}-$version.tgz" ;;
esac
exit 0'
  export OBS_POLL_SECONDS=0 OBS_PVC_SECONDS=0 OBS_HEALTH_SECONDS=0
}

install_obs() {
  run "$REPO_ROOT/scripts/observability/install-observability.sh"
}

line_of() {
  grep -n -F -- "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

@test "a tampered chart archive stops the install before any cluster call" {
  printf 'tampered\n' >"$BATS_TEST_TMPDIR/grafana.tgz"
  install_obs
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch for chart grafana 14.6.1"* ]]
  refute grep -q '^helm upgrade' "$CALLS"
  refute grep -q '^kubectl' "$CALLS"
}

@test "the steps and waits run in order with their timeouts" {
  FAKE_SECRET_MISSING=1 install_obs
  [ "$status" -eq 0 ]
  secret="$(line_of 'kubectl create -f -')"
  module="$(line_of 'helm upgrade --install observability-metrics-prometheus')"
  crds="$(line_of 'kubectl wait --for=condition=Established --timeout=5m')"
  operator="$(line_of 'rollout status deployment/prometheus-operator --timeout=5m')"
  reconciled="$(line_of 'get prometheus openchoreo-observability -o json')"
  sts="$(line_of 'rollout status statefulset/alertmanager-openchoreo-observability --timeout=5m')"
  pvc="$(line_of 'get pvc prometheus-openchoreo-observability-db-prometheus-openchoreo-observability-0')"
  adapter="$(line_of 'rollout status deployment/metrics-adapter-prometheus --timeout=5m')"
  manifests="$(line_of 'kubectl apply --server-side --field-manager=oss-platform -f -')"
  grafana="$(line_of 'helm upgrade --install grafana')"
  health="$(line_of '/api/v1/namespaces/monitoring/services/http:grafana:80/proxy/api/health')"
  for n in "$secret" "$module" "$crds" "$operator" "$reconciled" "$sts" "$pvc" "$adapter" "$manifests" "$grafana" "$health"; do
    [ -n "$n" ]
  done
  [ "$secret" -lt "$module" ] && [ "$module" -lt "$crds" ] && [ "$crds" -lt "$operator" ]
  [ "$operator" -lt "$reconciled" ] && [ "$reconciled" -lt "$sts" ] && [ "$sts" -lt "$pvc" ]
  [ "$pvc" -lt "$adapter" ] && [ "$adapter" -lt "$manifests" ] && [ "$manifests" -lt "$grafana" ]
  [ "$grafana" -lt "$health" ]
  grep -q 'helm upgrade --install observability-metrics-prometheus .* --timeout 10m' "$CALLS"
  refute grep -q 'helm upgrade .*--wait' "$CALLS"
  [[ "$output" == *"just open-grafana"* && "$output" == *"just show-grafana-password"* ]]
}

@test "a StatefulSet the operator never creates fails the install and is named" {
  FAKE_NO_STS=alertmanager-openchoreo-observability install_obs
  [ "$status" -eq 1 ]
  [[ "$output" == *"statefulset/alertmanager-openchoreo-observability did not appear in openchoreo-observability-plane within 0s (the Prometheus Operator creates it; alertmanager/openchoreo-observability is not reconciled)"* ]]
  refute grep -q 'helm upgrade --install grafana' "$CALLS"
}

@test "the image digests reach Helm as bare hex, and the node port comes from the registry" {
  install_obs
  [ "$status" -eq 0 ]
  grep -q "helm upgrade --install grafana .*--set-string image.sha=$(printf 'a%.0s' {1..64})" "$CALLS"
  grep -q "sidecar.image.sha=$(printf 'b%.0s' {1..64})" "$CALLS"
  refute grep -q 'sha=sha256:' "$CALLS"
  grep -q 'helm upgrade --install grafana .*--set service.nodePort=30030' "$CALLS"
}

@test "a generated password never appears in the output or in an argument" {
  FAKE_SECRET_MISSING=1 install_obs
  [ "$status" -eq 0 ]
  password="$(sed -n 's/^  "admin-password": "\(.*\)"$/\1/p' "$KUBECTL_STDIN_LOG")"
  [ "${#password}" -eq 32 ]
  [[ "$output" != *"$password"* ]]
  refute grep -qF "$password" "$CALLS"
  [[ "$output" == *"created monitoring/grafana-admin"* ]]
}

@test "a second install keeps the Secret" {
  install_obs
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept monitoring/grafana-admin"* ]]
  refute grep -q '^kubectl create -f -' "$CALLS"
}
