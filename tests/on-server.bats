#!/usr/bin/env bats
# Tests for scripts/on-server.sh, run from a scratch checkout with fake ssh, rsync and
# hostname. The remote command string is also run through zsh (the server's login shell) and
# bash against a scratch "server" to prove that arguments arrive unchanged.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib"
  cp "$REPO_ROOT/scripts/on-server.sh" "$REPO_ROOT/scripts/sync-server.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/delegate.sh" "$CO/scripts/lib/"
  impl scripts/show-state.sh
  impl scripts/setup-server.sh
  impl scripts/foundation/create-cluster.sh
  impl scripts/foundation/probe.sh
  impl scripts/a/twin.sh
  impl scripts/b/twin.sh
  fake hostname
  fake rsync
  # ssh: the preflight (-n) succeeds; the delegated call saves its remote command string
  fake ssh 'for a in "$@"; do [[ "$a" == -n ]] && exit "${FAKE_SSH_PREFLIGHT_STATUS:-0}"; last=$a; done
printf "%s" "$last" >"$BATS_TEST_TMPDIR/remote-cmd"
exit "${FAKE_SSH_STATUS:-0}"'
}

# impl <path>: an implementation that prints its path, arguments and delegation markers
impl() {
  mkdir -p "$(dirname "$CO/$1")"
  cat >"$CO/$1" <<IMPL
#!/usr/bin/env bash
printf 'ran %s' "$1"
for a in "\$@"; do printf ' [%s]' "\$a"; done
printf ' on=%s locked=%s\n' "\$OSS_PLATFORM_ON_SERVER" "\$OSS_PLATFORM_LOCKED"
IMPL
  chmod +x "$CO/$1"
}

on_server() {
  "$CO/scripts/on-server.sh" "$@"
}

no_ssh_or_rsync() {
  [ ! -f "$CALLS" ] || ! grep -qE '^(ssh|rsync) ' "$CALLS"
}

@test "a delegated run runs in place" {
  OSS_PLATFORM_ON_SERVER=1 run on_server show-state 'a b' =x
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/show-state.sh [a b] [=x] on=1 locked=1" ]
  no_ssh_or_rsync
}

@test "OSS_PLATFORM_SERVER=local runs in place" {
  OSS_PLATFORM_SERVER=local run on_server show-state
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/show-state.sh on=1 locked=1" ]
  no_ssh_or_rsync
}

@test "typed on the server itself, a recipe runs in place" {
  FAKE_HOSTNAME=u-server run on_server show-state
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/show-state.sh on=1 locked=1" ]
  no_ssh_or_rsync
}

@test "an implementation in a capability folder is found" {
  OSS_PLATFORM_SERVER=local run on_server create-cluster --name x
  [ "$output" = "ran scripts/foundation/create-cluster.sh [--name] [x] on=1 locked=1" ]
}

@test "--run runs the named command with its fixed arguments first" {
  OSS_PLATFORM_SERVER=local run on_server probe-cluster --run scripts/foundation/probe.sh up -- 'a b'
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/foundation/probe.sh [up] [a b] on=1 locked=1" ]
}

@test "an ambiguous or missing implementation fails before any sync" {
  run on_server twin
  [ "$status" -eq 1 ]
  [[ "$output" == *"ambiguous implementation: scripts/a/twin.sh scripts/b/twin.sh"* ]]
  run on_server nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"no implementation"* ]]
  no_ssh_or_rsync
}

@test "from a workstation it syncs, then runs just <recipe> through bash over ssh" {
  export CI=true
  run on_server setup-server 'a b' =x
  [ "$status" -eq 0 ]
  run grep -E '^(ssh|rsync) ' "$CALLS"
  [[ "${lines[0]}" == "ssh -n "* ]]
  [[ "${lines[1]}" == "rsync "*" $CO/ u-server:oss-platform/" ]]
  [[ "${lines[2]}" == "ssh -o BatchMode=yes u-server bash -c "* ]]
  cmd="$(cat "$BATS_TEST_TMPDIR/remote-cmd")"
  [[ "$cmd" == "bash -c "* ]]
  inner="$(eval "printf '%s' ${cmd#bash -c }")"
  [[ "$inner" == "cd oss-platform && export OSS_PLATFORM_ON_SERVER=1 PATH=\"\$PWD/.tools/bin:\$HOME/.local/bin:\$PATH\" && scripts/install-tools.sh --quiet just && exec just setup-server a\\ b =x" ]]
}

@test "VERIFY_ROWS set on the workstation is not sent, and a warning says so" {
  export CI=true VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  run on_server setup-server
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: VERIFY_ROWS is not sent to the server, so \`just setup-server\` writes no rows"* ]]
  [[ "$(cat "$BATS_TEST_TMPDIR/remote-cmd")" != *VERIFY_ROWS* ]]
  [ ! -e "$VERIFY_ROWS" ]
}

@test "VERIFY_ROWS on the server raises no warning" {
  OSS_PLATFORM_SERVER=local VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl" run on_server show-state
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/show-state.sh on=1 locked=1" ]
}

@test "the remote command keeps 'a b' and =x intact through zsh and bash, and returns 3" {
  run on_server setup-server 'a b' =x "it's" '$HOME' '*'
  [ "$status" -eq 0 ]
  remote="$BATS_TEST_TMPDIR/remote"
  mkdir -p "$remote/oss-platform/scripts" "$remote/oss-platform/.tools/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$remote/oss-platform/scripts/install-tools.sh"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >"$HOME/args"\nexit 3\n' >"$remote/oss-platform/.tools/bin/just"
  chmod +x "$remote/oss-platform/scripts/install-tools.sh" "$remote/oss-platform/.tools/bin/just"
  expected="$(printf '%s\n' setup-server 'a b' =x "it's" '$HOME' '*')"
  shells=(bash)
  if command -v zsh >/dev/null; then shells+=(zsh); fi
  for shell in "${shells[@]}"; do
    rm -f "$remote/args"
    run env HOME="$remote" bash -c 'cd "$HOME" && exec "$1" -c "$2"' _ "$shell" "$(cat "$BATS_TEST_TMPDIR/remote-cmd")"
    [ "$status" -eq 3 ]
    [ "$(cat "$remote/args")" = "$expected" ]
  done
}

@test "no workstation value reaches the remote command line" {
  export GH_TOKEN=ghp_dontleakthis OSS_PLATFORM_HOME="$BATS_TEST_TMPDIR/store-unique-path"
  printf 'SECRET_FROM_ENV=leaky\n' >"$CO/.env"
  run on_server setup-server
  [ "$status" -eq 0 ]
  cmd="$(cat "$BATS_TEST_TMPDIR/remote-cmd")"
  [[ "$cmd" != *ghp_dontleakthis* ]]
  [[ "$cmd" != *store-unique-path* ]]
  [[ "$cmd" != *leaky* ]]
  [[ "$cmd" != *"$BATS_TEST_TMPDIR"* ]]
}

@test "the remote exit status becomes the local one" {
  FAKE_SSH_STATUS=3 run on_server setup-server
  [ "$status" -eq 3 ]
}

@test "an unreachable server fails with the D3 message" {
  FAKE_SSH_PREFLIGHT_STATUS=255 OSS_PLATFORM_SERVER=nonexistent.invalid run on_server setup-server
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot reach server 'nonexistent.invalid' over ssh."* ]]
  [[ "$output" == *"Set OSS_PLATFORM_SERVER=local in .env"* ]]
}

@test "a busy server exits 75 without syncing" {
  FAKE_SSH_PREFLIGHT_STATUS=75 run on_server setup-server
  [ "$status" -eq 75 ]
  [[ "$output" == *"another server recipe is still running on u-server"* ]]
  run ! grep -q '^rsync' "$CALLS"
}

@test "on the server a held lock makes a run wait, but a nested locked call does not" {
  mkdir -p "$HOME/.local/state/oss-platform"
  flock "$HOME/.local/state/oss-platform/server.lock" sleep 4 &
  sleep 0.5
  OSS_PLATFORM_LOCK_WAIT=1 OSS_PLATFORM_SERVER=local run on_server show-state
  [ "$status" -eq 75 ]
  [[ "$output" == *"another server recipe is still running"* ]]
  OSS_PLATFORM_ON_SERVER=1 OSS_PLATFORM_LOCKED=1 OSS_PLATFORM_LOCK_WAIT=1 run on_server show-state
  [ "$status" -eq 0 ]
  [ "$output" = "ran scripts/show-state.sh on=1 locked=1" ]
  wait
}
