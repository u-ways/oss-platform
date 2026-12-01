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

# lib <bash source> [arg…]: run the source with the library loaded and the pins of the tests set
lib() {
  local source=$1
  shift
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/lib/common.sh"
source "$REPO_ROOT/scripts/policies/lib.sh"
GATEKEEPER_VERSION=3.23.1 GATEKEEPER_CHART_REPO=https://charts.example.test/gk
GATEKEEPER_CHART_SHA256=$SUM GATEKEEPER_IMAGE_DIGEST=sha256:aaa GATEKEEPER_CRDS_IMAGE_DIGEST=sha256:bbb
GATEKEEPER_PROBE_IMAGE_VERSION=8.20.0 GATEKEEPER_PROBE_IMAGE_DIGEST=sha256:ccc
'"$source" _ "$@"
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

@test "policy discovery lists every policy folder but _fixtures, sorted" {
  run lib 'policy_dirs'
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf "$REPO_ROOT/policies/%s\n" cell-labels code-coverage require-rollout required-labels root-prevention vulnerability-scan)" ]
}

@test "the examples of a policy are its top-level allowed and denied files, not the reviews" {
  run lib 'policy_examples "$POLICIES_DIR/require-rollout"'
  [ "$status" -eq 0 ]
  [[ "$output" == *"/require-rollout/examples/allowed-deployment-replicas-zero.yaml"* ]]
  [[ "$output" == *"/require-rollout/examples/denied-bare-pod-in-production.yaml"* ]]
  [[ "$output" != *reviews* ]]
  [ "${#lines[@]}" -eq "$(find "$REPO_ROOT/policies/require-rollout/examples" -maxdepth 1 -name '*.yaml' | wc -l)" ]
  [ "${#lines[@]}" -eq 16 ]
}

@test "the fixture lookups read the namespace labels" {
  run lib 'fixture_namespaces'
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' dp-default-demo-development-0a1b2c3d dp-default-demo-staging-5e6f7a8b dp-default-demo-production-1a2b3c4d openchoreo-data-plane default)" ]
  run lib 'fixture_environment dp-default-demo-production-1a2b3c4d; fixture_environment openchoreo-data-plane; echo end'
  [ "$output" = "$(printf 'production\n\nend')" ]
  run lib 'fixture_is_control_plane default && echo yes; fixture_is_control_plane openchoreo-data-plane || echo no'
  [ "$output" = "$(printf 'yes\nno')" ]
}

@test "an unknown fixture namespace fails the lookup" {
  run lib 'fixture_environment team-a'
  [ "$status" -ne 0 ]
}

@test "each fixture namespace maps to the live namespace its examples are replayed in" {
  run lib 'for ns in $(fixture_namespaces); do printf "%s=%s\n" "$ns" "$(test_namespace_for "$ns")"; done'
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    dp-default-demo-development-0a1b2c3d=guardrails-test-development \
    dp-default-demo-staging-5e6f7a8b=guardrails-test-staging \
    dp-default-demo-production-1a2b3c4d=guardrails-test-production \
    openchoreo-data-plane=guardrails-test-unpoliced \
    default=default)" ]
  run lib 'test_namespace_for team-a'
  [ "$status" -ne 0 ]
}

@test "denial parsing extracts every constraint tag of a Gatekeeper denial" {
  denial='Error from server (Forbidden): error when creating "STDIN": admission webhook "validation.gatekeeper.sh" denied the request: [enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)
[enforce-vulnerability-scanning] Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)
[enforce-code-coverage-simple] Missing required annotation: commit-sha'
  run lib 'denial_tags <<<"$1"' "$denial"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'enforce-code-coverage-simple\nenforce-vulnerability-scanning')" ]
  run lib 'denial_tags <<<"deployment.apps/api created (server dry run)"; echo end'
  [ "$output" = end ]
}

@test "denial lines keep each tagged message, in order, without kubectl's prefix" {
  denial='Error from server (Forbidden): error when creating "STDIN": admission webhook "validation.gatekeeper.sh" denied the request: [enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)
[enforce-vulnerability-scanning] Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)'
  run lib 'denial_lines <<<"$1"' "$denial"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' '[enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)' \
    '[enforce-vulnerability-scanning] Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)')" ]
  run lib 'denial_lines <<<"deployment.apps/api created (server dry run)"; echo end'
  [ "$output" = end ]
}

@test "the capstone check ids map to the examples the design names" {
  run lib 'for e in vulnerability-scan/denied-deployment-vulnerable code-coverage/denied-deployment-unknown-sha \
    root-prevention/denied-pod-root require-rollout/allowed-deployment-staging cell-labels/denied-environment-label-override \
    code-coverage/allowed-deployment; do printf "%s=%s\n" "$e" "$(named_check_for "$e")"; done'
  [ "$output" = "$(printf '%s\n' vulnerability-scan/denied-deployment-vulnerable=deny-vulnerable-image-deployment \
    code-coverage/denied-deployment-unknown-sha=deny-unknown-commit-sha root-prevention/denied-pod-root=deny-root-pod \
    require-rollout/allowed-deployment-staging=allow-deployment-outside-production \
    cell-labels/denied-environment-label-override=deny-cell-label-override code-coverage/allowed-deployment=)" ]
}

@test "every example a check id names exists" {
  while IFS= read -r key; do
    [ -f "$REPO_ROOT/policies/${key%%/*}/examples/${key#*/}.yaml" ]
  done < <(sed -n 's/^    \([a-z-]*\/[a-z-]*\)) echo .*/\1/p' "$REPO_ROOT/scripts/policies/lib.sh")
  [ "$(sed -n 's/^    \([a-z-]*\/[a-z-]*\)) echo .*/\1/p' "$REPO_ROOT/scripts/policies/lib.sh" | wc -l)" -eq 15 ]
}
