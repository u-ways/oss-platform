#!/usr/bin/env bats
# No published default appears outside its list, and the layer never references the metrics
# module (spec: Published defaults are replaced; Observability plane with OpenSearch logs and
# traces). The planted values are read from the list itself.

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the layer and the docs pass as committed" {
  run_checks no-defaults
  [ "$status" -eq 0 ]
}

@test "a published password in a values file fails and is named" {
  printf 'password: "%s"\n' "$(published secret 1)" >>"$ROOT_COPY/platform/openchoreo/control-plane/values-control-plane.yaml"
  run_checks no-defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"platform/openchoreo/control-plane/values-control-plane.yaml:"*"published secret value"* ]]
}

@test "a published client secret in a doc fails and is named" {
  printf '\nThe secret is `%s`.\n' "$(published secret 6)" >>"$ROOT_COPY/docs/platform-core.md"
  run_checks no-defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"docs/platform-core.md:"*"published secret value"* ]]
}

@test "a published OpenSearch login fails and is named" {
  printf 'auth: %s\n' "$(published opensearch-user 2)" >>"$ROOT_COPY/platform/openchoreo/observability-plane/values-logs-opensearch.yaml"
  run_checks no-defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"published OpenSearch login"* ]]
}

@test "an OpenBao root token set to the published value fails" {
  printf 'server:\n  dev:\n    devRootToken: %s\n' "$(published setting | cut -d= -f2)" >>"$ROOT_COPY/platform/openchoreo/render/values-openbao-render.yaml"
  run_checks no-defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenBao dev root token set to the published value"* ]]
}

@test "the list file itself is not scanned" {
  run_checks no-defaults
  [ "$status" -eq 0 ]
  grep -q '^secret ' "$ROOT_COPY/platform/openchoreo/published-defaults.txt"
}

@test "a reference to the metrics module fails and is named" {
  printf '# helm install %s\n' "observability-metrics-""prometheus" >>"$ROOT_COPY/scripts/openchoreo/install-openchoreo.sh"
  run_checks no-defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/openchoreo/install-openchoreo.sh:"*"references the metrics module"* ]]
}
