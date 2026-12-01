#!/usr/bin/env bats
# Every ThunderID placeholder resolves, and every Secret key the setup Job reads is produced by
# the credentials tool (spec: Declarative identity bootstrap).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
  VALUES="$ROOT_COPY/platform/openchoreo/identity/values-thunder.yaml"
}

@test "the ThunderID values pass as committed" {
  run_checks thunder
  [ "$status" -eq 0 ]
}

@test "a placeholder outside setup.secretEnv fails and is named" {
  sed -i 's/{{ .OC_USER_SRE_PASSWORD }}/{{ .OC_USER_SRE_SECRET }}/' "$VALUES"
  run_checks thunder
  [ "$status" -ne 0 ]
  [[ "$output" == *"placeholder {{ .OC_USER_SRE_SECRET }} is neither in setup.secretEnv nor provided by the chart"* ]]
}

@test "the chart-provided PUBLIC_URL is allowed" {
  grep -q '{{ .PUBLIC_URL }}' "$VALUES"
  run_checks thunder
  [ "$status" -eq 0 ]
}

@test "a secretEnv key the credentials tool does not produce fails" {
  yq -i '.setup.secretEnv[0].secretKey = "OC_NOT_GENERATED"' "$VALUES"
  run_checks thunder
  [ "$status" -ne 0 ]
  [[ "$output" == *"setup reads thunder-bootstrap-secrets/OC_NOT_GENERATED, which the credentials tool does not produce"* ]]
}

@test "a passwordRef key the credentials tool does not produce fails" {
  yq -i '.setup.admin.passwordRef.key = "CONSOLE_PASSWORD"' "$VALUES"
  run_checks thunder
  [ "$status" -ne 0 ]
  [[ "$output" == *"thunder-bootstrap-secrets/CONSOLE_PASSWORD"* ]]
}
