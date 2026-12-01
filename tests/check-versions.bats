#!/usr/bin/env bats
# Tests for scripts/check-versions.sh, run against scratch versions files.

load helpers

setup() {
  common_setup
  FILE="$BATS_TEST_TMPDIR/versions.env"
  SUM_A="$(printf 'a%.0s' {1..64})"
  COMMIT="$(printf 'b%.0s' {1..40})"
  cat >"$FILE" <<VERSIONS
# shellcheck shell=bash
TOOLS_CHECK="just bats"

JUST_VERSION=1.59.0
JUST_SHA256_LINUX_AMD64=$SUM_A
BATS_VERSION=v1.14.0
BATS_COMMIT=$COMMIT
VERSIONS
}

check_versions() {
  "$REPO_ROOT/scripts/check-versions.sh" "$@"
}

@test "the repository's versions.env passes" {
  run check_versions
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a well-formed file passes" {
  run check_versions "$FILE"
  [ "$status" -eq 0 ]
}

@test "a duplicate key names the key and both line numbers" {
  printf 'JUST_VERSION=1.60.0\n' >>"$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"duplicate key JUST_VERSION on lines 4 and 8"* ]]
}

@test "a checksum with 63 characters is named" {
  sed -i "s/^JUST_SHA256_LINUX_AMD64=.*/JUST_SHA256_LINUX_AMD64=${SUM_A:1}/" "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"JUST_SHA256_LINUX_AMD64: a SHA-256 must be 64 lower-case hex digits (got 63 characters)"* ]]
}

@test "an upper-case checksum is named" {
  sed -i "s/^JUST_SHA256_LINUX_AMD64=.*/JUST_SHA256_LINUX_AMD64=${SUM_A^^}/" "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"JUST_SHA256_LINUX_AMD64: a SHA-256 must be 64 lower-case hex digits"* ]]
}

@test "a malformed commit is named" {
  sed -i "s/^BATS_COMMIT=.*/BATS_COMMIT=abc123/" "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"BATS_COMMIT: a commit must be 40 lower-case hex digits"* ]]
}

@test "a platform suffix other than LINUX_AMD64, LINUX_ARM64 or ANY is rejected" {
  printf 'JUST_SHA256_LINUX_X86_64=%s\n' "$SUM_A" >>"$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"JUST_SHA256_LINUX_X86_64: the platform suffix must be LINUX_AMD64, LINUX_ARM64 or ANY"* ]]
}

@test "a line that is not KEY=value is rejected" {
  # shellcheck disable=SC2016 # the literal $(id) is the point of the test
  printf 'export FOO=1\nlower_key=2\nCMD=$(id)\n' >>"$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *":8: expected KEY=value"* ]]
  [[ "$output" == *":9: expected KEY=value"* ]]
  [[ "$output" == *":10: CMD: the value must be a plain word"* ]]
}

@test "a tool in a group without a checksum names the expected key" {
  sed -i 's/^TOOLS_CHECK=.*/TOOLS_CHECK="just bats"\nTOOLS_SERVER="k3d"\nK3D_VERSION=v5.9.0/' "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"k3d (TOOLS_SERVER): missing K3D_SHA256_LINUX_AMD64"* ]]
}

@test "a tool in a group without a version is named" {
  sed -i '/^JUST_VERSION=/d' "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"just (TOOLS_CHECK): missing JUST_VERSION (or JUST_VERSION_KEY)"* ]]
}

@test "a tool missing from the installer table is named" {
  printf 'TOOLS_SERVER="gator"\nGATOR_VERSION=3.23.1\nGATOR_SHA256_LINUX_AMD64=%s\n' "$SUM_A" >>"$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"gator (TOOLS_SERVER): not in the installer table"* ]]
}

@test "a _VERSION_KEY alias to an existing key is accepted when the tool has an installer row" {
  checkout="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$checkout/scripts/lib"
  cp "$REPO_ROOT/scripts/check-versions.sh" "$checkout/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$checkout/scripts/lib/"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" just bats gator\n' >"$checkout/scripts/install-tools.sh"
  chmod +x "$checkout/scripts/install-tools.sh"
  printf 'TOOLS_SERVER="gator"\nGATEKEEPER_VERSION=3.23.1\nGATOR_VERSION_KEY=GATEKEEPER_VERSION\nGATOR_SHA256_LINUX_AMD64=%s\n' "$SUM_A" >>"$FILE"
  run "$checkout/scripts/check-versions.sh" "$FILE"
  [ "$status" -eq 0 ]
}

@test "a _VERSION_KEY that names a missing key is rejected" {
  sed -i 's/^JUST_VERSION=.*/JUST_VERSION_KEY=NOPE_VERSION/' "$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"JUST_VERSION_KEY names NOPE_VERSION, which is not set"* ]]
}

@test "_VERSION and _VERSION_KEY together are rejected" {
  printf 'SHARED_VERSION=1\nJUST_VERSION_KEY=SHARED_VERSION\n' >>"$FILE"
  run check_versions "$FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"just (TOOLS_CHECK): set JUST_VERSION or JUST_VERSION_KEY, not both"* ]]
}
