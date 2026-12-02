#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/check-progressive-delivery.sh: the check names, the pins
# and releases checks and the zero-test guards. The heavy checks (guardrails, probe) run in
# `just check` itself.

load ../helpers
load fixture

setup() {
  pd_setup
  pd_tree
  CHECK="$REPO_ROOT/scripts/progressive-delivery/check-progressive-delivery.sh"
}

@test "the pins check passes on the repository's versions.env" {
  run "$CHECK" --no-bats pins
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS pins" ]
}

@test "a missing or malformed pin is named" {
  sed -i '/^ROLLOUT_PROBE_IMAGE=/d' "$OSS_PLATFORM_VERSIONS_FILE"
  sed -i 's/^ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST=sha256:/ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST=/' "$OSS_PLATFORM_VERSIONS_FILE"
  run "$CHECK" --no-bats pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing ROLLOUT_PROBE_IMAGE"* ]]
  printf 'ROLLOUT_PROBE_IMAGE=ghcr.io/u-ways/oss-platform/rollout-probe:latest\n' >>"$OSS_PLATFORM_VERSIONS_FILE"
  run "$CHECK" --no-bats pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST must be sha256:"* ]]
  [[ "$output" == *"ROLLOUT_PROBE_IMAGE must be ghcr.io/u-ways/oss-platform/rollout-probe:<40 hex>@sha256:<64 hex>"* ]]
}

@test "kustomize must be in both tool groups" {
  sed -i 's/ kustomize"$/"/' "$OSS_PLATFORM_VERSIONS_FILE"
  run "$CHECK" --no-bats pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"kustomize is not in TOOLS_CHECK"* && "$output" == *"kustomize is not in TOOLS_SERVER"* ]]
}

@test "an unknown check is named" {
  run "$CHECK" --no-bats nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL nope: unknown check (known: pins probe-pins releases fetch unittest bats guardrails probe)"* ]]
}

@test "a folder without tests fails the unittest and bats checks" {
  mkdir -p "$OSS_PD_ROOT/tests/progressive-delivery"
  run "$CHECK" unittest bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"unittest found no tests"* ]]
  [[ "$output" == *"bats found no tests"* ]]
}

@test "the releases check passes on the repository's records" {
  cp -R "$REPO_ROOT/releases" "$OSS_PD_ROOT/"
  run "$CHECK" --no-bats releases
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS releases" ]
}

@test "the releases check refuses an extra document, a wrong kind and a stray snapshot" {
  cp -R "$REPO_ROOT/releases" "$OSS_PD_ROOT/"
  dir="$OSS_PD_ROOT/releases/default/rollout-drill"
  printf -- '---\napiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRoleBinding\nmetadata:\n  name: x\n' >>"$dir/production.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: rollout-drill-0000000000\n  namespace: default\n' >"$dir/rollout-drill-0000000000.yaml"
  mkdir -p "$OSS_PD_ROOT/releases/Bad_NS/x"
  run "$CHECK" --no-bats releases
  [ "$status" -eq 1 ]
  [[ "$output" == *"releases/Bad_NS/x: the namespace and component folders must be DNS labels"* ]]
  [[ "$output" == *"releases/default/rollout-drill/production.yaml must hold exactly one YAML document"* ]]
  [[ "$output" == *"releases/default/rollout-drill/rollout-drill-0000000000.yaml must be ComponentRelease rollout-drill-0000000000 in namespace default owned by component rollout-drill"* ]]
}
