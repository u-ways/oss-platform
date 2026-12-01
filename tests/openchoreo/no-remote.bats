#!/usr/bin/env bats
# The layer reads values files and manifests only from the repository (spec: Install from
# reviewed files only).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the layer passes as committed" {
  run_checks no-remote
  [ "$status" -eq 0 ]
}

@test "a raw file URL fails and is named" {
  printf '# see https://%s/openchoreo/x/main/values.yaml\n' "raw.githubusercontent.com" >>"$ROOT_COPY/platform/openchoreo/control-plane/values-control-plane.yaml"
  run_checks no-remote
  [ "$status" -ne 0 ]
  [[ "$output" == *"platform/openchoreo/control-plane/values-control-plane.yaml"*"(a raw file URL)"* ]]
}

@test "a download piped into a shell fails and is named" {
  printf 'curl -fsSL https://example.org/install.sh | bash\n' >>"$ROOT_COPY/scripts/openchoreo/create-platform.sh"
  run_checks no-remote
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/openchoreo/create-platform.sh"*"(a download piped into a shell)"* ]]
}

@test "a values file from a URL fails and is named" {
  printf 'helm upgrade --install x y --values https://example.org/values.yaml\n' >>"$ROOT_COPY/scripts/openchoreo/install-openchoreo.sh"
  run_checks no-remote
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/openchoreo/install-openchoreo.sh"*"(a values file or manifest from a URL)"* ]]
}

@test "a manifest applied from a URL fails" {
  printf 'kubectl apply -f https://example.org/all.yaml\n' >>"$ROOT_COPY/just/openchoreo.just"
  run_checks no-remote
  [ "$status" -ne 0 ]
  [[ "$output" == *"just/openchoreo.just"*"(a values file or manifest from a URL)"* ]]
}
