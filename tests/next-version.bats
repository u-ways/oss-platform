#!/usr/bin/env bats
# Tests for scripts/next-version.sh against a scratch git repository with lightweight tags.

load helpers

setup() {
  common_setup
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO"
  printf '0\n' >"$REPO/.project-version"
  make_repo "$REPO"
  cd "$REPO" || return 1
}

tag() {
  local t
  for t in "$@"; do git tag "$t"; done
}

next() {
  "$REPO_ROOT/scripts/next-version.sh"
}

@test "major 0 with no tag gives v0.1.0" {
  run next
  [ "$status" -eq 0 ]
  [ "$output" = "v0.1.0" ]
}

@test "the highest tag's minor goes up and the patch resets" {
  tag v0.1.0 v0.3.2 v0.2.9
  run next
  [ "$output" = "v0.4.0" ]
}

@test "versions sort numerically, not as text" {
  tag v0.9.0 v0.10.0
  run next
  [ "$output" = "v0.11.0" ]
}

@test "a new major over older tags gives v<major>.0.0" {
  tag v0.9.0
  printf '1\n' >.project-version
  run next
  [ "$output" = "v1.0.0" ]
}

@test "tags that are not vX.Y.Z are ignored" {
  tag v0.2.0 v0.5.0-rc.1 v1 latest v0.7
  run next
  [ "$output" = "v0.3.0" ]
}

@test "a tag with a higher major than .project-version is an error" {
  tag v0.2.0 v2.0.0
  run next
  [ "$status" -eq 1 ]
  [[ "$output" == *"tag v2.0.0 has a higher major than .project-version (0)"* ]]
}

@test "a .project-version that is not an integer is an error" {
  printf 'one\n' >.project-version
  run next
  [ "$status" -eq 1 ]
  [[ "$output" == *".project-version must hold one integer"* ]]
}
