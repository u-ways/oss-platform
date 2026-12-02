#!/usr/bin/env bats
# Tests for scripts/runtime-security/check-runtime-security.sh (task 2.3): the pins check reads
# versions.env, and unknown checks are refused. The lint, unittest and bats checks run their own
# suites (lint.bats and the unittest modules), so they are not repeated here.
# covers: scripts/runtime-security/lib.sh

load ../helpers
load fixture

setup() {
  rs_setup
}

@test "the pins check passes on the repository's versions.env" {
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats pins
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'PASS pins\n1 passed, 0 failed')" ]
}

@test "a missing or malformed pin is named" {
  rs_versions
  sed -i -e '/^FALCO_TEST_IMAGE=/d' -e 's/^FALCO_IMAGE_DIGEST=.*/FALCO_IMAGE_DIGEST=latest/' "$OSS_PLATFORM_VERSIONS_FILE"
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL pins: versions.env: missing FALCO_TEST_IMAGE"* ]]
  printf 'FALCO_TEST_IMAGE=busybox:latest\n' >>"$OSS_PLATFORM_VERSIONS_FILE"
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats pins
  [[ "$output" == *"FAIL pins: versions.env: FALCO_IMAGE_DIGEST must be sha256:<64 lower-case hex digits>"* ]]
}

@test "helm and yq must be in both tool groups" {
  rs_versions
  printf 'TOOLS_CHECK="helm yq"\nTOOLS_SERVER="helm"\n' >>"$OSS_PLATFORM_VERSIONS_FILE"
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"versions.env: yq is not in TOOLS_SERVER"* ]]
}

@test "the unittest check runs the layer's Python tests" {
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats unittest
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'PASS unittest\n1 passed, 0 failed')" ]
}

@test "a failing unittest case fails the check" {
  dir="$BATS_TEST_TMPDIR/tests"
  mkdir -p "$dir"
  printf 'import unittest\n\nclass T(unittest.TestCase):\n    def test_x(self):\n        self.fail("deliberate")\n' >"$dir/test_fail.py"
  RS_TESTS_DIR="$dir" run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats unittest
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL unittest"* ]]
}

@test "a failing bats case fails the check" {
  dir="$BATS_TEST_TMPDIR/tests"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bats\n@test "deliberate" {\n  false\n}\n' >"$dir/fail.bats"
  RS_TESTS_DIR="$dir" run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL bats: not ok 1 deliberate"* ]]
}

@test "an unknown check is refused" {
  run "$REPO_ROOT/scripts/runtime-security/check-runtime-security.sh" --no-bats nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL nope: unknown check (known: pins lint unittest bats)"* ]]
}
