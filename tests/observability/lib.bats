#!/usr/bin/env bats
# Tests for scripts/observability/lib.sh: the port registry lookup, the verified chart fetch, the
# Grafana arguments (digests as bare hex) and the layer pod selection.

load ../helpers
load fixture

setup() {
  obs_setup
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  printf 'module archive\n' >"$BATS_TEST_TMPDIR/module.tgz"
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cat >"$OSS_PLATFORM_VERSIONS_FILE" <<EOF2
OBSERVABILITY_METRICS_CHART=oci://registry.example.test/charts/observability-metrics-prometheus
OBSERVABILITY_METRICS_VERSION=0.8.0
OBSERVABILITY_METRICS_CHART_SHA256=$(sha256sum "$BATS_TEST_TMPDIR/module.tgz" | cut -d' ' -f1)
GRAFANA_CHART=oci://registry.example.test/charts/grafana
GRAFANA_CHART_VERSION=14.6.1
GRAFANA_CHART_SHA256=$(printf '0%.0s' {1..64})
GRAFANA_VERSION=13.3.2
GRAFANA_IMAGE_DIGEST=sha256:$(printf 'a%.0s' {1..64})
GRAFANA_SIDECAR_VERSION=2.14.3
GRAFANA_SIDECAR_IMAGE_DIGEST=sha256:$(printf 'b%.0s' {1..64})
EOF2
  export FAKE_MODULE="$BATS_TEST_TMPDIR/module.tgz"
  fake helm '
case "$1" in
  pull)
    dest=""; repo=$2; version=""
    while (($#)); do case "$1" in --destination) dest=$2 ;; --version) version=$2 ;; esac; shift; done
    case "$repo" in
      *observability-metrics-prometheus) cp "$FAKE_MODULE" "$dest/observability-metrics-prometheus-$version.tgz" ;;
      *grafana) printf "tampered\n" >"$dest/grafana-$version.tgz" ;;
    esac ;;
esac'
}

lib() {
  run bash -c 'set -euo pipefail; source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/lib/kube.sh"
    source "$REPO_ROOT/scripts/observability/lib.sh"; load_versions; '"$1"
}

@test "the registry lookup reads a column of the grafana row" {
  lib 'obs_registry node; obs_registry workstation; obs_registry server'
  [ "$status" -eq 0 ]
  [ "$output" = $'30030\n3000\n3000' ]
}

@test "a registry without a grafana row is named" {
  export OSS_PLATFORM_PORTS_FILE="$BATS_TEST_TMPDIR/ports.tsv"
  grep -v '^grafana' "$REPO_ROOT/platform/foundation/ports.tsv" >"$OSS_PLATFORM_PORTS_FILE"
  lib 'obs_registry node'
  [ "$status" -ne 0 ]
  [[ "$output" == *"no port registry row named grafana"* ]]
}

@test "a verified chart is pulled once into the cache, then reused" {
  lib 'obs_fetch_chart module; obs_fetch_chart module'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$OSS_CHART_CACHE/observability-metrics-prometheus-0.8.0.tgz" ]
  [ "$(grep -c '^helm pull' "$CALLS")" -eq 1 ]
}

@test "a checksum mismatch deletes the archive and stops before any further command" {
  lib 'obs_fetch_chart grafana; echo REACHED'
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch for chart grafana 14.6.1"* ]]
  [[ "$output" != *REACHED* ]]
  [ ! -e "$OSS_CHART_CACHE/grafana-14.6.1.tgz" ]
}

@test "the Grafana arguments take the registry's ports and pass the digests as bare hex" {
  lib 'obs_grafana_args; printf "%s\n" "${OBS_GRAFANA_ARGS[@]}"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"service.nodePort=30030"* ]]
  [[ "$output" == *'grafana\.ini.server.root_url=http://localhost:3000'* ]]
  [[ "$output" == *"image.tag=13.3.2-distroless"* ]]
  [[ "$output" == *"image.sha=$(printf 'a%.0s' {1..64})"* ]]
  [[ "$output" == *"sidecar.image.sha=$(printf 'b%.0s' {1..64})"* ]]
  [[ "$output" != *"sha=sha256:"* ]]
}

@test "the layer's pods are the union of its selectors, without duplicates" {
  fake kubectl '
case "$*" in
  *"app.kubernetes.io/instance in (observability-metrics-prometheus)"*) echo "{\"items\":[{\"metadata\":{\"uid\":\"1\",\"name\":\"prometheus-operator-x\"}}]}" ;;
  *"app=metrics-adapter-prometheus"*) echo "{\"items\":[{\"metadata\":{\"uid\":\"2\",\"name\":\"metrics-adapter-prometheus-x\"}}]}" ;;
  *"app.kubernetes.io/instance in (grafana)"*) echo "{\"items\":[{\"metadata\":{\"uid\":\"3\",\"name\":\"grafana-x\"}},{\"metadata\":{\"uid\":\"1\",\"name\":\"prometheus-operator-x\"}}]}" ;;
  *) echo "{\"items\":[]}" ;;
esac'
  lib 'obs_layer_pods | jq -r ".[].metadata.name"'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sort | tr '\n' ' ')" = "grafana-x metrics-adapter-prometheus-x prometheus-operator-x " ]
  grep -q -- '-n monitoring get pods -l app.kubernetes.io/instance in (grafana)' "$CALLS"
  grep -q -- '-n openchoreo-observability-plane get pods -l app=metrics-adapter-prometheus' "$CALLS"
}

@test "dashboard targets resolve the data source type and fill every variable kind" {
  lib 'obs_dashboard_targets <<<"{\"uid\":\"u\",\"title\":\"T\",\"templating\":{\"list\":[{\"name\":\"ds\",\"type\":\"datasource\",\"query\":\"prometheus\"},{\"name\":\"iv\",\"type\":\"interval\"}]},\"panels\":[{\"title\":\"L\",\"datasource\":{\"type\":\"loki\",\"uid\":\"x\"},\"targets\":[{\"expr\":\"{a=\\\"b\\\"}\"}]},{\"title\":\"P\",\"datasource\":\"\$ds\",\"targets\":[{\"expr\":\"rate(x{n=~\\\"\$namespace\\\",m=\\\"\${pod:regex}\\\"}[\$iv]) + \$__interval_ms + \$__range_ms + \$__range_s + 0 * \$__rate_interval\"}]}]}"'
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == *'"type":"loki"'* ]]
  [[ "${lines[1]}" == *'"type":"prometheus"'* ]]
  [[ "${lines[1]}" == *'rate(x{n=~\".*\",m=\".*\"}[5m]) + 300000 + 300000 + 300 + 0 * 5m'* ]]
}
