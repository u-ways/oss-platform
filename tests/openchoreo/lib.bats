#!/usr/bin/env bats
# Tests for scripts/openchoreo/lib.sh: verified chart and manifest fetches, the release table
# and the URL and published-default scanners. helm and curl are fakes; nothing is downloaded.

load ../helpers

setup() {
  common_setup
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts" OSS_GATEWAY_API_CACHE="$BATS_TEST_TMPDIR/gateway-api"
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cp "$REPO_ROOT/versions.env" "$OSS_PLATFORM_VERSIONS_FILE"
  printf 'fake chart archive\n' >"$BATS_TEST_TMPDIR/good.tgz"
  GOOD_SHA="$(sha256sum "$BATS_TEST_TMPDIR/good.tgz" | cut -d' ' -f1)"
  sed -i "s/^OPENBAO_CHART_SHA256=.*/OPENBAO_CHART_SHA256=$GOOD_SHA/" "$OSS_PLATFORM_VERSIONS_FILE"
  # fake helm pull: copy FAKE_CHART into the -d directory under the chart's archive name
  fake helm 'dir=""; version=""; ref=""
while (($#)); do case "$1" in -d) dir=$2; shift ;; --version) version=$2; shift ;; oci://*) ref=$1 ;; esac; shift; done
cp "$FAKE_CHART" "$dir/${ref##*/}-$version.tgz"'
  export FAKE_CHART="$BATS_TEST_TMPDIR/good.tgz"
}

drive() {
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/lib/common.sh"
source "$REPO_ROOT/scripts/openchoreo/lib.sh"
load_versions
'"$1"
}

@test "fetch_chart pulls a missing archive, verifies it and prints its cached path" {
  run drive 'fetch_chart openbao'
  [ "$status" -eq 0 ]
  [ "$output" = "$OSS_CHART_CACHE/openbao-0.25.6.tgz" ]
  [ -f "$OSS_CHART_CACHE/openbao-0.25.6.tgz" ]
  grep -qx 'helm pull oci://ghcr.io/openbao/charts/openbao --version 0.25.6 -d .*' "$CALLS"
}

@test "fetch_chart adds the v that cert-manager's and kgateway's chart versions carry" {
  sed -i "s/^KGATEWAY_CHART_SHA256=.*/KGATEWAY_CHART_SHA256=$GOOD_SHA/" "$OSS_PLATFORM_VERSIONS_FILE"
  run drive 'fetch_chart kgateway'
  [ "$status" -eq 0 ]
  [ "$output" = "$OSS_CHART_CACHE/kgateway-v2.3.11.tgz" ]
  grep -q -- '--version v2.3.11 ' "$CALLS"
}

@test "a cached archive is not pulled again" {
  mkdir -p "$OSS_CHART_CACHE"
  cp "$BATS_TEST_TMPDIR/good.tgz" "$OSS_CHART_CACHE/openbao-0.25.6.tgz"
  run drive 'fetch_chart openbao'
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

@test "a checksum mismatch exits non-zero, names both checksums and leaves nothing to apply" {
  printf 'tampered\n' >"$BATS_TEST_TMPDIR/bad.tgz"
  export FAKE_CHART="$BATS_TEST_TMPDIR/bad.tgz"
  bad="$(sha256sum "$BATS_TEST_TMPDIR/bad.tgz" | cut -d' ' -f1)"
  run drive 'fetch_chart openbao; echo APPLY-RAN'
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for chart openbao 0.25.6: expected $GOOD_SHA, got $bad"* ]]
  [[ "$output" != *APPLY-RAN* ]]
  [ ! -e "$OSS_CHART_CACHE/openbao-0.25.6.tgz" ]
}

@test "a tampered cached archive is deleted and refused" {
  mkdir -p "$OSS_CHART_CACHE"
  printf 'tampered\n' >"$OSS_CHART_CACHE/openbao-0.25.6.tgz"
  run drive 'fetch_chart openbao'
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for chart openbao 0.25.6"* ]]
  [ ! -e "$OSS_CHART_CACHE/openbao-0.25.6.tgz" ]
}

@test "a failed pull names the chart" {
  fake helm 'echo "unauthorized" >&2; exit 1'
  run drive 'fetch_chart openbao'
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot pull chart oci://ghcr.io/openbao/charts/openbao 0.25.6: unauthorized"* ]]
}

@test "fetch_gateway_api verifies the manifest before anything uses it" {
  printf 'kind: CustomResourceDefinition\n' >"$BATS_TEST_TMPDIR/standard-install.yaml"
  sed -i "s/^GATEWAY_CRDS_SHA256=.*/GATEWAY_CRDS_SHA256=$(sha256sum "$BATS_TEST_TMPDIR/standard-install.yaml" | cut -d' ' -f1)/" "$OSS_PLATFORM_VERSIONS_FILE"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/standard-install.yaml"
  fake curl
  run drive 'fetch_gateway_api'
  [ "$status" -eq 0 ]
  [ "$output" = "$OSS_GATEWAY_API_CACHE/1.5.1/standard-install.yaml" ]
  grep -q 'https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.5.1/standard-install.yaml' "$CALLS"
}

@test "a Gateway API manifest with another checksum is refused and deleted" {
  printf 'something else\n' >"$BATS_TEST_TMPDIR/standard-install.yaml"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/standard-install.yaml"
  fake curl
  run drive 'fetch_gateway_api; echo APPLY-RAN'
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for Gateway API v1.5.1 standard-install.yaml: expected 751002b3b91a87f7ae3bd2517c79a47a8d7ed6702901808a1cf9bd97d284f9b8, got "* ]]
  [[ "$output" != *APPLY-RAN* ]]
  [ ! -e "$OSS_GATEWAY_API_CACHE/1.5.1/standard-install.yaml" ]
}

@test "the release table covers every release once, with a values file that exists" {
  run drive 'oc_releases'
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk '{print $1}' | sort | uniq -d)" = "" ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 12 ]
  while read -r _ _ _ _ _ _ _ values; do
    [[ "$values" == - || -f "$REPO_ROOT/platform/openchoreo/$values" ]]
  done <<<"$output"
}

@test "an unknown release is refused" {
  run drive 'oc_release nonesuch'
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown release nonesuch"* ]]
}

@test "the URL rule keeps gateway hosts on their ports and loopback for the callbacks only" {
  cat >"$BATS_TEST_TMPDIR/urls.yaml" <<'YAML'
ok1: http://api.openchoreo.localhost:8180/api/v1
ok2: http://observer.openchoreo.localhost:11080/health
ok3: http://development-default.openchoreoapis.localhost:19080/x
ok4: http://openchoreo-api.openchoreo-control-plane.svc.cluster.local:8080/api/v1
ok5: http://127.0.0.1:55152/auth-callback
ok6: http://127.0.0.1:8200
bad1: http://thunder.openchoreo.localhost/oauth2/token
bad2: http://observer.openchoreo.localhost:8180
bad3: http://openchoreoapis.localhost:8180
bad4: http://localhost:7007/callback
YAML
  run drive "oc_url_problems '$BATS_TEST_TMPDIR/urls.yaml'"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 4 ]
  [[ "$output" == *"http://thunder.openchoreo.localhost/oauth2/token: the console, API and ThunderID are on port 8180"* ]]
  [[ "$output" == *"http://observer.openchoreo.localhost:8180: the observer is on port 11080"* ]]
  [[ "$output" == *"http://openchoreoapis.localhost:8180: applications are on port 19080"* ]]
  [[ "$output" == *"http://localhost:7007/callback: loopback URLs are allowed only for the client callbacks"* ]]
}
