#!/usr/bin/env bats
# Every vendored or derived upstream file is named in NOTICE, and the licence text exists.

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "NOTICE passes as committed" {
  run_checks notice
  [ "$status" -eq 0 ]
}

@test "a vendored path missing from NOTICE fails and is named" {
  sed -i '/component-traits\/hpa-trait.yaml/d' "$ROOT_COPY/NOTICE"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/defaults/upstream/component-traits/hpa-trait.yaml"* ]]
}

@test "a derived values file missing from NOTICE fails and is named" {
  sed -i '\|platform/openchoreo/identity/values-thunder.yaml|d' "$ROOT_COPY/NOTICE"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/identity/values-thunder.yaml"* ]]
}

@test "a new file that says it is modified from upstream must be named" {
  printf '# Modified from install/k3d/x.yaml at OpenChoreo v1.3.3\nkey: value\n' >"$ROOT_COPY/platform/openchoreo/control-plane/extra.yaml"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/control-plane/extra.yaml"* ]]
}

@test "a file that holds upstream's content in other words must be named too" {
  printf "# Our environments, upstream's content from samples/getting-started/all.yaml\nkey: value\n" \
    >"$ROOT_COPY/platform/openchoreo/defaults/extra.yaml"
  printf '# Copied unchanged from\n# samples/getting-started/project.yaml at v1.3.3\nkey: value\n' \
    >"$ROOT_COPY/platform/openchoreo/defaults/extra-copied.yaml"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/defaults/extra-copied.yaml"* ]]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/defaults/extra.yaml"* ]]
}

@test "the environments and the pipeline taken from upstream are named" {
  sed -i '\|platform/openchoreo/defaults/environments.yaml|d' "$ROOT_COPY/NOTICE"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOTICE does not name platform/openchoreo/defaults/environments.yaml"* ]]
}

@test "a missing licence text fails" {
  rm "$ROOT_COPY/LICENSES/Apache-2.0.txt"
  run_checks notice
  [ "$status" -ne 0 ]
  [[ "$output" == *"LICENSES/Apache-2.0.txt is missing"* ]]
}
