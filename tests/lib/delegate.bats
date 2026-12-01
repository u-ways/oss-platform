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

@test "OSS_PLATFORM_SERVER defaults to u-server, and an empty value stays empty" {
  run bash -c 'unset OSS_PLATFORM_SERVER; source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/lib/delegate.sh"; printf "%s|%s" "$OSS_PLATFORM_SERVER" "$OSS_PLATFORM_REMOTE_DIR"'
  [ "$output" = "u-server|oss-platform" ]
  run bash -c 'OSS_PLATFORM_SERVER= ; source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/lib/delegate.sh"; printf "[%s]" "$OSS_PLATFORM_SERVER"'
  [ "$output" = "[]" ]
}

@test "server_host strips the user and the domain" {
  OSS_PLATFORM_SERVER=me@u-server.tail1234.ts.net run server_host
  [ "$output" = "u-server" ]
  OSS_PLATFORM_SERVER=u-server run server_host
  [ "$output" = "u-server" ]
}

@test "run_here: a delegated run runs here" {
  fake hostname
  OSS_PLATFORM_ON_SERVER=1 run run_here
  [ "$status" -eq 0 ]
}

@test "run_here: an empty or local server runs here" {
  fake hostname
  OSS_PLATFORM_SERVER="" run run_here
  [ "$status" -eq 0 ]
  OSS_PLATFORM_SERVER=local run run_here
  [ "$status" -eq 0 ]
}

@test "run_here: the server's own host name runs here" {
  fake hostname
  FAKE_HOSTNAME=u-server OSS_PLATFORM_SERVER=me@u-server.example.org run run_here
  [ "$status" -eq 0 ]
}

@test "run_here: any other machine delegates, and CI=true changes nothing" {
  fake hostname
  run run_here
  [ "$status" -eq 1 ]
  CI=true GITHUB_ACTIONS=true run run_here
  [ "$status" -eq 1 ]
}

@test "sync_rsync_args holds the sync flags" {
  sync_rsync_args /tmp/excludes
  [ "${RSYNC_ARGS[*]}" = "-az --delete-after --rsync-path=mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock rsync --exclude=/.git --exclude-from=/tmp/excludes --filter=:- .gitignore -e ssh -o BatchMode=yes" ]
}

@test "take_server_lock waits, then exits 75 naming the host" {
  fake hostname
  mkdir -p "$HOME/.local/state/oss-platform"
  flock "$HOME/.local/state/oss-platform/server.lock" sleep 5 &
  sleep 0.5
  OSS_PLATFORM_LOCK_WAIT=1 run bash -c 'source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/lib/delegate.sh"; take_server_lock'
  [ "$status" -eq 75 ]
  [[ "$output" == *"another server recipe is still running on workstation"* ]]
  kill %1 2>/dev/null || true
}
