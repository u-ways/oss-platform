#!/usr/bin/env bats
# The probe's pins (task 2.5 of add-progressive-delivery): check-progressive-delivery's probe-pins
# check fails when the pinned tag is not the sources' tag, or when the guardrails lack the probe's
# coverage or scan data.

load ../helpers
load fixture

setup() {
  pd_setup
  pd_tree
  CHECK="$REPO_ROOT/scripts/progressive-delivery/check-progressive-delivery.sh"
  TAG="$(sed -n 's|^ROLLOUT_PROBE_IMAGE=.*:\([0-9a-f]\{40\}\)@.*|\1|p' "$OSS_PLATFORM_VERSIONS_FILE")"
}

@test "the repository's pins pass" {
  run "$CHECK" --no-bats probe-pins
  [ "$status" -eq 0 ]
  [ "$TAG" = "$("$REPO_ROOT/scripts/progressive-delivery/probe-tag.sh")" ]
}

@test "a probe source change without a new pin fails, naming the expected tag" {
  printf '// changed\n' >>"$OSS_PD_ROOT/platform/progressive-delivery/probe/main.go"
  want="$("$REPO_ROOT/scripts/progressive-delivery/probe-tag.sh")"
  run "$CHECK" --no-bats probe-pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"ROLLOUT_PROBE_IMAGE pins tag $TAG, but the probe sources give $want"* ]]
}

@test "a missing coverage entry fails" {
  yq -i "del(.spec.parameters.coverageData[\"$TAG\"])" "$OSS_PD_ROOT/policies/code-coverage/constraint.yaml"
  run "$CHECK" --no-bats probe-pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"no coverage entry for the probe tag $TAG"* ]]
}

@test "coverage below 80 fails" {
  yq -i ".spec.parameters.coverageData[\"$TAG\"] = 79.9" "$OSS_PD_ROOT/policies/code-coverage/constraint.yaml"
  run "$CHECK" --no-bats probe-pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"coverage 79.9"*"below 80"* ]]
}

@test "missing scan data fails" {
  yq -i "del(.spec.parameters.vulnerabilityData[\"ghcr.io/u-ways/oss-platform/rollout-probe:$TAG\"])" \
    "$OSS_PD_ROOT/policies/vulnerability-scan/constraint.yaml"
  run "$CHECK" --no-bats probe-pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"no scan data for ghcr.io/u-ways/oss-platform/rollout-probe:$TAG"* ]]
}
