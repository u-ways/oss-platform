#!/usr/bin/env bats
# Tests for scripts/policies/lib.sh: the chart and image pins, policy discovery, the fixture
# lookups and the helpers of the live verification.

load ../helpers

setup() {
  common_setup
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  printf 'chart archive\n' >"$BATS_TEST_TMPDIR/chart.tgz"
  SUM="$(sha256sum "$BATS_TEST_TMPDIR/chart.tgz" | cut -d' ' -f1)"
  export FAKE_CHART="$BATS_TEST_TMPDIR/chart.tgz" SUM
  fake helm 'while (($#)); do if [[ "$1" == --destination ]]; then cp "$FAKE_CHART" "$2/gatekeeper-3.23.1.tgz"; fi; shift; done'
}

# lib <bash source>: run the source with the library loaded and the pins of the tests set
lib() {
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/lib/common.sh"
source "$REPO_ROOT/scripts/policies/lib.sh"
GATEKEEPER_VERSION=3.23.1 GATEKEEPER_CHART_REPO=https://charts.example.test/gk
GATEKEEPER_CHART_SHA256=$SUM GATEKEEPER_IMAGE_DIGEST=sha256:aaa GATEKEEPER_CRDS_IMAGE_DIGEST=sha256:bbb
GATEKEEPER_PROBE_IMAGE_VERSION=8.20.0 GATEKEEPER_PROBE_IMAGE_DIGEST=sha256:ccc
'"$1"
}

@test "the chart archive is pulled once into the cache and verified" {
  run lib 'gk_chart_archive; gk_chart_archive'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" ]
  [ "${lines[1]}" = "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" ]
  [ "$(grep -c '^helm pull gatekeeper --repo https://charts.example.test/gk --version 3.23.1 --destination ' "$CALLS")" -eq 1 ]
}

@test "a tampered archive is deleted and named with both checksums" {
  mkdir -p "$OSS_CHART_CACHE"
  printf 'other\n' >"$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz"
  actual="$(sha256sum "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" | cut -d' ' -f1)"
  run lib 'gk_chart_archive'
  [ "$status" -ne 0 ]
  [[ "$output" == *"expected $SUM, got $actual"* ]]
  [ ! -e "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" ]
}

@test "a failed pull names the chart and leaves no file" {
  fake helm 'echo "Error: chart not found" >&2; exit 1'
  run lib 'gk_chart_archive'
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot pull chart gatekeeper 3.23.1 from https://charts.example.test/gk: Error: chart not found"* ]]
  [ -z "$(ls -A "$OSS_CHART_CACHE")" ]
}

@test "every image value is tag@digest from the pins, and the CRD hook names its own repository" {
  run lib 'gk_image_args'
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' image.release=v3.23.1@sha256:aaa \
    preInstall.crdRepository.image.repository=openpolicyagent/gatekeeper-crds \
    preInstall.crdRepository.image.tag=v3.23.1@sha256:bbb \
    postInstall.labelNamespace.image.tag=v3.23.1@sha256:bbb \
    postInstall.probeWebhook.image.tag=8.20.0@sha256:ccc)" ]
}

@test "the expected release values are the values file plus the image values" {
  run lib 'gk_expected_values'
  [ "$status" -eq 0 ]
  [ "$(jq -r '.replicas' <<<"$output")" = 2 ]
  [ "$(jq -r '.validatingWebhookCheckIgnoreFailurePolicy' <<<"$output")" = Ignore ]
  [ "$(jq -r '.image.release' <<<"$output")" = v3.23.1@sha256:aaa ]
  [ "$(jq -r '.postInstall.probeWebhook.enabled' <<<"$output")" = true ]
  [ "$(jq -r '.postInstall.probeWebhook.image.tag' <<<"$output")" = 8.20.0@sha256:ccc ]
  # sorted keys, so Helm's answer compares as text
  [ "$output" = "$(jq -cS . <<<"$output")" ]
}
