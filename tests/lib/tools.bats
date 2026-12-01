#!/usr/bin/env bats
# Tests for scripts/lib/tools.sh.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  # shellcheck source=scripts/lib/tools.sh
  source "$REPO_ROOT/scripts/lib/tools.sh"
  export HELM_VERSION=4.3.2 GATEKEEPER_VERSION=3.23.1 GATOR_VERSION_KEY=GATEKEEPER_VERSION
}

# pinned <tool> <version> <output> [store version]: a fake tool in the store, linked on PATH
pinned() {
  local dir="$OSS_PLATFORM_HOME/tools/$1/${4:-$2}"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$3" >"$dir/$1"
  chmod +x "$dir/$1"
  ln -sfn "$dir/$1" "$BATS_TEST_TMPDIR/bin/$1"
}

@test "a pinned tool in the store that reports its version passes" {
  pinned helm 4.3.2 "v4.3.2+g8346aaa"
  run pinned_tool_check helm
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a shared version key is followed" {
  pinned gator 3.23.1 "gator version v3.23.1 (Feature State: beta), opa/v1.17.1"
  run pinned_tool_check gator
  [ "$status" -eq 0 ]
}

@test "another version names the tool, both versions and the fix" {
  pinned helm 4.3.2 "v4.3.0+gabcdef0"
  run pinned_tool_check helm
  [ "$status" -eq 1 ]
  [ "$output" = 'helm reports version 4.3.0, but 4.3.2 is pinned; run `just setup-server`' ]
}

@test "a tool outside the store is refused, naming where it resolves and its version" {
  mkdir -p "$BATS_TEST_TMPDIR/system"
  printf '#!/usr/bin/env bash\necho v4.3.0+g0\n' >"$BATS_TEST_TMPDIR/system/helm"
  chmod +x "$BATS_TEST_TMPDIR/system/helm"
  PATH="$BATS_TEST_TMPDIR/system:$PATH" run pinned_tool_check helm
  [ "$status" -eq 1 ]
  [[ "$output" == "helm: $BATS_TEST_TMPDIR/system/helm resolves to $BATS_TEST_TMPDIR/system/helm (version 4.3.0), not the pinned 4.3.2 in the tool store; run \`just setup-server\`" ]]
}

@test "a missing tool is named" {
  # Only the test's own bin: CI runners ship a system helm.
  PATH="$BATS_TEST_TMPDIR/bin" run pinned_tool_check helm
  [ "$status" -eq 1 ]
  [[ "$output" == 'helm: not installed (pinned 4.3.2); run `just setup-server`' ]]
}

@test "tool_version reads the first version of each tool's output" {
  pinned occ 1.3.3 "$(printf 'Client:\n  Version:      1.3.3\n  Git Revision: 5336791f')"
  pinned k3d 5.9.0 "$(printf 'k3d version v5.9.0\nk3s version v1.35.5-k3s1 (default)')"
  [ "$(tool_version occ)" = 1.3.3 ]
  [ "$(tool_version k3d)" = 5.9.0 ]
}
