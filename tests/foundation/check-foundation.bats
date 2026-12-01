#!/usr/bin/env bats
# Tests for scripts/foundation/check-foundation.sh. Each check runs against a scratch tree
# (--root) holding a copy of the repository's files with one defect, so the real files stay
# the passing case.

load ../helpers

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/root"
  mkdir -p "$FIX"
  cp "$REPO_ROOT/versions.env" "$FIX/"
}

check_foundation() {
  "$REPO_ROOT/scripts/foundation/check-foundation.sh" "$@"
}

# set_key <KEY> <value>: rewrite (or add) one line of the scratch versions.env
set_key() {
  if grep -q "^$1=" "$FIX/versions.env"; then
    sed -i "s|^$1=.*|$1=$2|" "$FIX/versions.env"
  else
    printf '%s=%s\n' "$1" "$2" >>"$FIX/versions.env"
  fi
}

@test "every check passes on the repository itself" {
  run check_foundation
  [ "$status" -eq 0 ]
  [[ "$output" != *FAIL* ]]
  [[ "$output" == *"PASS pins"* ]]
  [[ "$output" == *"PASS installer-keys"* ]]
  [[ "$output" == *"PASS kubectl-skew"* ]]
}

@test "the pin checks pass on an unchanged copy of versions.env" {
  run check_foundation --root "$FIX" pins installer-keys kubectl-skew
  [ "$status" -eq 0 ]
  [ "${lines[3]}" = "3 passed, 0 failed" ]
}

@test "pins: a missing key fails and names it" {
  sed -i '/^HELM_SHA256_LINUX_AMD64=/d' "$FIX/versions.env"
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL pins: versions.env: missing HELM_SHA256_LINUX_AMD64"* ]]
}

@test "pins: a version with a leading v fails" {
  set_key K3D_VERSION v5.9.0
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_VERSION=v5.9.0 must be a bare version N.N.N"* ]]
}

@test "pins: a tag-only image fails" {
  set_key PROBE_IMAGE ghcr.io/stefanprodan/podinfo:6.17.0
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"PROBE_IMAGE=ghcr.io/stefanprodan/podinfo:6.17.0 must be <repository>:<tag>@sha256:<64 hex digits>"* ]]
}

@test "pins: a short checksum fails" {
  set_key K3D_SHA256_LINUX_AMD64 06d8f25bc3a9
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_SHA256_LINUX_AMD64 must be 64 lower-case hex digits (got 12 characters)"* ]]
}

@test "pins: a _LINUX_X86_64 key fails" {
  set_key K3D_SHA256_LINUX_X86_64 "$(printf 'a%.0s' {1..64})"
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_SHA256_LINUX_X86_64 uses the suffix _LINUX_X86_64"* ]]
}

@test "installer-keys: an OCC_VERSION key fails" {
  set_key OCC_VERSION 1.3.3
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"versions.env sets OCC_VERSION; occ shares OPENCHOREO_VERSION through OCC_VERSION_KEY instead"* ]]
}

@test "installer-keys: a CLI that reads its own version fails" {
  sed -i 's/^GATOR_VERSION_KEY=.*/GATOR_VERSION=3.23.1/' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"gator: reads GATOR_VERSION; it must share GATEKEEPER_VERSION through GATOR_VERSION_KEY"* ]]
}

@test "installer-keys: a checksum key the installer looks up but versions.env lacks fails" {
  sed -i '/^OCC_SHA256_LINUX_AMD64=/d' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"occ: the installer reads OCC_SHA256_LINUX_AMD64, which versions.env does not set"* ]]
}

@test "installer-keys: a server group without a shared-version CLI fails" {
  sed -i 's/^TOOLS_SERVER=.*/TOOLS_SERVER="just k3d kubectl helm kubectl-argo-rollouts gator"/' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"TOOLS_SERVER lacks occ"* ]]
}

@test "kubectl-skew: a kubectl minor other than the node's fails and names both versions" {
  set_key KUBECTL_VERSION 1.37.1
  run check_foundation --root "$FIX" kubectl-skew
  [ "$status" -eq 1 ]
  [[ "$output" == *"KUBECTL_VERSION 1.37.1 (minor 1.37) differs from the K3S_IMAGE tag v1.36.6-k3s1 (minor 1.36)"* ]]
}

@test "an unknown check is rejected" {
  run check_foundation nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown check 'nonesuch'"* ]]
}
