#!/usr/bin/env bats
# Tests for scripts/check-justfile.sh against scratch justfiles.

load helpers

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$FIX/just" "$FIX/scripts"
  cat >"$FIX/justfile" <<'JUSTFILE'
set shell := ["bash", "-euo", "pipefail", "-c"]

import "just/example.just"

# List the recipes
default:
    @just --list

# Run every check
[group('check')]
check:
    true

# Install the server tools
[group('server')]
[positional-arguments]
setup-server *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Copy the tree to the server
[group('server')]
sync-server:
    true
JUSTFILE
  printf '' >"$FIX/just/example.just"
  executable "$FIX/scripts/setup-server.sh"
}

executable() {
  mkdir -p "$(dirname "$1")"
  printf '#!/usr/bin/env bash\n' >"$1"
  chmod +x "$1"
}

check_justfile() {
  "$REPO_ROOT/scripts/check-justfile.sh" "$FIX/justfile"
}

@test "the repository's justfile passes" {
  run "$REPO_ROOT/scripts/check-justfile.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a conforming fixture passes" {
  run check_justfile
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a badly named recipe in an imported file is named with the rule" {
  printf '# Lint things\n[group('"'"'check'"'"')]\nlint:\n    true\n' >"$FIX/just/example.just"
  run check_justfile
  [ "$status" -eq 1 ]
  [ "$output" = "recipe lint: name must be [verb]-[noun] in lower-case kebab case" ]
}

@test "a recipe without a description is named" {
  printf '[group('"'"'cluster'"'"')]\nshow-nodes:\n    true\n' >"$FIX/just/example.just"
  run check_justfile
  [ "$status" -eq 1 ]
  [ "$output" = "recipe show-nodes: no description; add a comment line above the recipe" ]
}

@test "a recipe without a group is named" {
  printf '# Show the nodes\nshow-nodes:\n    true\n' >"$FIX/just/example.just"
  run check_justfile
  [ "$status" -eq 1 ]
  [[ "$output" == "recipe show-nodes: no group"* ]]
}

@test "private recipes are not checked" {
  printf '[private]\nhelper:\n    true\n\n_other:\n    true\n' >"$FIX/just/example.just"
  run check_justfile
  [ "$status" -eq 0 ]
}

@test "verify is an accepted aggregate" {
  printf '# Prove everything\nverify:\n    true\n' >"$FIX/just/example.just"
  run check_justfile
  [ "$status" -eq 0 ]
}

@test "a server recipe without an implementation is named" {
  rm "$FIX/scripts/setup-server.sh"
  run check_justfile
  [ "$status" -eq 1 ]
  [[ "$output" == "server recipe setup-server: no implementation"* ]]
}

@test "an implementation in a capability folder is accepted" {
  rm "$FIX/scripts/setup-server.sh"
  executable "$FIX/scripts/foundation/setup-server.sh"
  run check_justfile
  [ "$status" -eq 0 ]
}

@test "an ambiguous implementation names both files" {
  rm "$FIX/scripts/setup-server.sh"
  executable "$FIX/scripts/a/setup-server.sh"
  executable "$FIX/scripts/b/setup-server.sh"
  run check_justfile
  [ "$status" -eq 1 ]
  [ "$output" = "server recipe setup-server: ambiguous implementation: scripts/a/setup-server.sh scripts/b/setup-server.sh" ]
}

@test "a server recipe without positional arguments or with another body is rejected" {
  cat >"$FIX/just/example.just" <<'JUST'
# Show the state
[group('server')]
show-state:
    @scripts/on-server.sh {{ recipe_name() }}
JUST
  executable "$FIX/scripts/show-state.sh"
  run check_justfile
  [ "$status" -eq 1 ]
  [[ "$output" == *"server recipe show-state: missing [positional-arguments]"* ]]
  [[ "$output" == *"server recipe show-state: the body must be the single line"* ]]
}

@test "groups delivery and server hold a recipe to the server shape" {
  cat >"$FIX/just/example.just" <<'JUST'
# Promote a release
[group('delivery')]
[group('server')]
[positional-arguments]
promote-release *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Abort a release
[group('delivery')]
[group('server')]
abort-release:
    kubectl argo rollouts abort api
JUST
  executable "$FIX/scripts/delivery/promote-release.sh"
  run check_justfile
  [ "$status" -eq 1 ]
  [[ "$output" != *"promote-release"* ]]
  [[ "$output" == *"server recipe abort-release: missing [positional-arguments]"* ]]
  [[ "$output" == *"server recipe abort-release: the body must be the single line"* ]]
}

@test "an explicit --run command must be an executable file" {
  cat >"$FIX/just/example.just" <<'JUST'
# Probe the cluster
[group('server')]
[positional-arguments]
probe-cluster *args:
    @scripts/on-server.sh {{ recipe_name() }} --run scripts/foundation/probe.sh up -- "$@"
JUST
  run check_justfile
  [ "$status" -eq 1 ]
  [ "$output" = "server recipe probe-cluster: scripts/foundation/probe.sh is not an executable file" ]
  executable "$FIX/scripts/foundation/probe.sh"
  run check_justfile
  [ "$status" -eq 0 ]
}

@test "a mod line fails and explains that recipes are imported" {
  printf 'mod foundation\n' >>"$FIX/justfile"
  printf '# Create the cluster\n[group('"'"'cluster'"'"')]\ncreate-cluster:\n    true\n' >"$FIX/foundation.just"
  run check_justfile
  [ "$status" -eq 1 ]
  [[ "$output" == *"justfile:"*": mod is not allowed: recipes are imported, not namespaced"* ]]
}
