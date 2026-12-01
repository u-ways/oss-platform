#!/usr/bin/env bats
# The vendored upstream defaults stay byte-identical and listed (spec: Vendored upstream
# resources stay identical and attributed).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
  UP="$ROOT_COPY/platform/openchoreo/defaults/upstream"
}

@test "the vendored files pass as committed" {
  run_checks vendored
  [ "$status" -eq 0 ]
}

@test "an edited vendored file fails and is named" {
  printf '# local edit\n' >>"$UP/component-types/service.yaml"
  run_checks vendored
  [ "$status" -ne 0 ]
  [[ "$output" == *"component-types/service.yaml was edited"* ]]
}

@test "an unlisted file fails and is named" {
  printf 'kind: ClusterTrait\n' >"$UP/component-traits/extra-trait.yaml"
  run_checks vendored
  [ "$status" -ne 0 ]
  [[ "$output" == *"component-traits/extra-trait.yaml is not listed in SHA256SUMS"* ]]
}

@test "a listed file that is missing fails and is named" {
  rm "$UP/component-traits/vpa-trait.yaml"
  run_checks vendored
  [ "$status" -ne 0 ]
  [[ "$output" == *"component-traits/vpa-trait.yaml is listed but missing"* ]]
}
