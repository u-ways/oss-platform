#!/usr/bin/env bats
# Tests for scripts/lib/delegate.sh.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  # shellcheck source=scripts/lib/delegate.sh
  source "$REPO_ROOT/scripts/lib/delegate.sh"
  FIX="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$FIX/scripts"
}

executable() {
  mkdir -p "$(dirname "$FIX/$1")"
  printf '#!/usr/bin/env bash\n' >"$FIX/$1"
  chmod +x "$FIX/$1"
}

@test "resolve_impl prefers scripts/<recipe>.sh" {
  executable scripts/show-state.sh
  executable scripts/a/show-state.sh
  resolve_impl "$FIX" show-state
  [ "${IMPL[*]}" = "scripts/show-state.sh" ]
  [ "$IMPL_ARGC" -eq 0 ]
}

@test "resolve_impl finds the single capability script" {
  executable scripts/foundation/create-cluster.sh
  resolve_impl "$FIX" create-cluster
  [ "${IMPL[*]}" = "scripts/foundation/create-cluster.sh" ]
}

@test "resolve_impl names every match when ambiguous" {
  executable scripts/a/show-state.sh
  executable scripts/b/show-state.sh
  run resolve_impl "$FIX" show-state
  [ "$status" -eq 1 ]
  [ "$output" = "server recipe show-state: ambiguous implementation: scripts/a/show-state.sh scripts/b/show-state.sh" ]
}

@test "resolve_impl names the expected paths when nothing matches" {
  run resolve_impl "$FIX" show-state
  [ "$status" -eq 1 ]
  [[ "$output" == *"no implementation; expected scripts/show-state.sh or scripts/<capability>/show-state.sh"* ]]
}

@test "resolve_impl rejects a script that is not executable" {
  printf 'echo\n' >"$FIX/scripts/show-state.sh"
  run resolve_impl "$FIX" show-state
  [ "$status" -eq 1 ]
  [[ "$output" == *"scripts/show-state.sh is not an executable file"* ]]
}

@test "resolve_impl takes --run with fixed arguments up to --" {
  executable scripts/foundation/probe.sh
  resolve_impl "$FIX" probe-cluster --run scripts/foundation/probe.sh up -- a b
  [ "${IMPL[*]}" = "scripts/foundation/probe.sh up" ]
  [ "$IMPL_ARGC" -eq 4 ]
}

@test "resolve_impl accepts a --run command outside scripts/" {
  resolve_impl "$FIX" list-nodes --run kubectl get nodes --
  [ "${IMPL[*]}" = "kubectl get nodes" ]
}

@test "resolve_impl rejects a --run script that does not exist or lacks --" {
  run resolve_impl "$FIX" probe-cluster --run scripts/foundation/probe.sh up --
  [ "$status" -eq 1 ]
  [[ "$output" == *"scripts/foundation/probe.sh is not an executable file"* ]]
  run resolve_impl "$FIX" probe-cluster --run kubectl get nodes
  [ "$status" -eq 1 ]
  [[ "$output" == *"--run needs a closing --"* ]]
}
