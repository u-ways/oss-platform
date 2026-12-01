#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/probe-tag.sh: a 40-hex source digest that ignores the
# order files were written in and changes with any source byte or build-image pin.

load ../helpers
load fixture

setup() {
  pd_setup
  pd_tree
  TAG="$REPO_ROOT/scripts/progressive-delivery/probe-tag.sh"
}

@test "the tag is 40 lower-case hex characters" {
  run "$TAG"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9a-f]{40}$ ]]
}

@test "the tag of the repository and of a copy are equal, whatever order the files were written in" {
  want="$(OSS_PD_ROOT='' OSS_PLATFORM_VERSIONS_FILE='' "$TAG")"
  probe="$OSS_PD_ROOT/platform/progressive-delivery/probe"
  mkdir "$BATS_TEST_TMPDIR/shuffled"
  while IFS= read -r f; do
    cp "$f" "$BATS_TEST_TMPDIR/shuffled/"
  done < <(find "$probe" -maxdepth 1 -type f | sort -r)
  rm -r "$probe"
  mv "$BATS_TEST_TMPDIR/shuffled" "$probe"
  [ "$("$TAG")" = "$want" ]
}

@test "a changed source byte changes the tag" {
  before="$("$TAG")"
  printf '\n' >>"$OSS_PD_ROOT/platform/progressive-delivery/probe/server.go"
  [ "$("$TAG")" != "$before" ]
}

@test "a changed base-image pin changes the tag" {
  before="$("$TAG")"
  sed -i 's/^\(ROLLOUT_PROBE_BASE_IMAGE=.*@sha256:\).\(.*\)$/\1f\2/' "$OSS_PLATFORM_VERSIONS_FILE"
  [ "$("$TAG")" != "$before" ]
}

@test "the README does not change the tag" {
  before="$("$TAG")"
  printf 'more docs\n' >>"$OSS_PD_ROOT/platform/progressive-delivery/probe/README.md"
  [ "$("$TAG")" = "$before" ]
}

@test "missing sources are named" {
  rm "$OSS_PD_ROOT/platform/progressive-delivery/probe/main.go"
  run "$TAG"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the probe's sources are missing"* ]]
}
