#!/usr/bin/env bats
# Tests for scripts/openchoreo/update-openchoreo-defaults.sh: a shallow clone of the tag (a
# fake git copying a fixture tree), the listed files copied byte for byte, SHA256SUMS
# rewritten, nothing fetched from raw file URLs, and nothing done where the platform lives.

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/openchoreo" "$COPY/platform/openchoreo/defaults"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/delegate.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/openchoreo/lib.sh" "$REPO_ROOT/scripts/openchoreo/update-openchoreo-defaults.sh" "$COPY/scripts/openchoreo/"
  cp -R "$REPO_ROOT/platform/openchoreo/defaults/upstream" "$COPY/platform/openchoreo/defaults/"
  export FAKE_GIT_TREE="$BATS_TEST_TMPDIR/upstream"
  mkdir -p "$FAKE_GIT_TREE/samples"
  cp -R "$REPO_ROOT/platform/openchoreo/defaults/upstream" "$FAKE_GIT_TREE/samples/getting-started"
  rm "$FAKE_GIT_TREE/samples/getting-started/SHA256SUMS"
  printf '# changed upstream\n' >>"$FAKE_GIT_TREE/samples/getting-started/component-types/service.yaml"
  fake git
  fake hostname
}

@test "copies the listed files from the tag and rewrites SHA256SUMS" {
  run "$COPY/scripts/openchoreo/update-openchoreo-defaults.sh" v1.3.4
  [ "$status" -eq 0 ]
  grep -qx 'git -c advice.detachedHead=false clone --quiet --depth 1 --branch v1.3.4 https://github.com/openchoreo/openchoreo.git .*' "$CALLS"
  cmp "$FAKE_GIT_TREE/samples/getting-started/component-types/service.yaml" "$COPY/platform/openchoreo/defaults/upstream/component-types/service.yaml"
  grep -qx '# tag: v1.3.4' "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS"
  (cd "$COPY/platform/openchoreo/defaults/upstream" && grep -E '^[0-9a-f]{64}  ' SHA256SUMS | sha256sum -c --quiet)
  [ "$(grep -cE '^[0-9a-f]{64}  ' "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS")" -eq 10 ]
}

@test "a file missing at the tag changes nothing" {
  rm "$FAKE_GIT_TREE/samples/getting-started/component-traits/vpa-trait.yaml"
  before="$(cat "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS")"
  run "$COPY/scripts/openchoreo/update-openchoreo-defaults.sh" v1.3.4
  [ "$status" -ne 0 ]
  [[ "$output" == *"samples/getting-started/component-traits/vpa-trait.yaml does not exist at v1.3.4"* ]]
  [ "$(cat "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS")" = "$before" ]
}

@test "a tag that is not vX.Y.Z is refused" {
  run "$COPY/scripts/openchoreo/update-openchoreo-defaults.sh" main
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: update-openchoreo-defaults.sh <tag like v1.3.4>"* ]]
  [ ! -s "$CALLS" ]
}

@test "refuses to run where the platform lives" {
  export FAKE_HOSTNAME=u-server
  before="$(cat "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS")"
  run "$COPY/scripts/openchoreo/update-openchoreo-defaults.sh" v1.3.4
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just update-openchoreo-defaults` on the workstation'* ]]
  run ! grep -q '^git' "$CALLS"
  [ "$(cat "$COPY/platform/openchoreo/defaults/upstream/SHA256SUMS")" = "$before" ]
}
