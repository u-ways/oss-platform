#!/usr/bin/env bats
# Tests for scripts/sync-server.sh: its rsync flags against a real local rsync, and the
# script's preflight and argv with fakes.

load helpers

setup() {
  common_setup
  SRC="$BATS_TEST_TMPDIR/src"
  DST="$BATS_TEST_TMPDIR/dst"
  mkdir -p "$SRC/tools" "$DST"
  cp "$REPO_ROOT/.gitignore" "$SRC/"
  printf 'hello\n' >"$SRC/README.md"
  printf 'scratch\n' >"$SRC/scratch.txt"
  printf '[project]\n' >"$SRC/tools/pyproject.toml"
  make_repo "$SRC"
  # ignored local state that must never be copied
  printf 'TOKEN=secret\n' >"$SRC/.env"
  mkdir -p "$SRC/.tools/bin" "$SRC/.claude/worktrees/w"
  printf 'x\n' >"$SRC/.tools/bin/just"
  printf '{}\n' >"$SRC/.claude/settings.local.json"
  printf 'w\n' >"$SRC/.claude/worktrees/w/README.md"
}

# local_sync: what sync-server.sh runs, with a local destination
local_sync() {
  (
    # shellcheck source=scripts/lib/common.sh
    source "$REPO_ROOT/scripts/lib/common.sh"
    # shellcheck source=scripts/lib/delegate.sh
    source "$REPO_ROOT/scripts/lib/delegate.sh"
    ROOT="$SRC"
    excludes="$BATS_TEST_TMPDIR/excludes"
    write_personal_excludes "$excludes"
    sync_rsync_args "$excludes"
    rsync "${RSYNC_ARGS[@]}" "$SRC/" "$DST/"
  )
}

@test "ignored files, tool links and agent state are not copied" {
  run local_sync
  [ "$status" -eq 0 ]
  [ -f "$DST/README.md" ]
  [ -f "$DST/tools/pyproject.toml" ]
  [ ! -e "$DST/.env" ]
  [ ! -e "$DST/.tools" ]
  [ ! -e "$DST/.claude/settings.local.json" ]
  [ ! -e "$DST/.claude/worktrees" ]
  [ ! -e "$DST/.git" ]
}

@test "a file ignored only by the global excludes file is not copied" {
  mkdir -p "$XDG_CONFIG_HOME/git"
  printf '# personal\n**/notes.local.md\n' >"$XDG_CONFIG_HOME/git/ignore"
  printf 'mine\n' >"$SRC/notes.local.md"
  run local_sync
  [ "$status" -eq 0 ]
  [ ! -e "$DST/notes.local.md" ]
}

@test "a file ignored only by info/exclude is not copied" {
  printf 'draft.txt\n' >>"$SRC/.git/info/exclude"
  printf 'draft\n' >"$SRC/draft.txt"
  run local_sync
  [ "$status" -eq 0 ]
  [ ! -e "$DST/draft.txt" ]
}

@test "negations in the personal excludes are dropped with a warning" {
  mkdir -p "$XDG_CONFIG_HOME/git"
  printf '*.log\n!keep.log\n' >"$XDG_CONFIG_HOME/git/ignore"
  printf 'x\n' >"$SRC/keep.log"
  run --separate-stderr local_sync
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"git/ignore:2: skipping '!keep.log': the sync cannot honour negations"* ]]
  [ ! -e "$DST/keep.log" ]
}

@test "a deleted file is removed while ignored server state stays, on the first sync too" {
  mkdir -p "$DST/tools/.venv" "$DST/.tools/bin"
  printf 'marker\n' >"$DST/tools/.venv/marker"
  printf 'server\n' >"$DST/.env"
  printf 'stale\n' >"$DST/stale.txt"
  local_sync
  [ -f "$DST/tools/.venv/marker" ]
  [ "$(cat "$DST/.env")" = "server" ]
  [ ! -e "$DST/stale.txt" ]
  rm "$SRC/scratch.txt"
  local_sync
  [ ! -e "$DST/scratch.txt" ]
  [ -f "$DST/tools/.venv/marker" ]
}

@test "on the server there is nothing to sync" {
  fake hostname
  fake ssh
  fake rsync
  FAKE_HOSTNAME=u-server run "$REPO_ROOT/scripts/sync-server.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already on the server"* ]]
  OSS_PLATFORM_SERVER=local run "$REPO_ROOT/scripts/sync-server.sh"
  [ "$status" -eq 0 ]
  run grep -cE '^(ssh|rsync) ' "$CALLS"
  [ "$output" = "0" ]
}

@test "the sync preflights over ssh and then runs rsync to the remote directory" {
  fake hostname
  fake ssh
  fake rsync
  run "$REPO_ROOT/scripts/sync-server.sh"
  [ "$status" -eq 0 ]
  run grep -E '^(ssh|rsync) ' "$CALLS"
  [[ "${lines[0]}" == "ssh -n -o BatchMode=yes -o ConnectTimeout=10 u-server mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock true" ]]
  [[ "${lines[1]}" == "rsync -az --delete-after --rsync-path=mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock rsync --exclude=/.git --exclude-from="*" --filter=:- .gitignore -e ssh -o BatchMode=yes $REPO_ROOT/ u-server:oss-platform/" ]]
}

@test "an unreachable server fails before syncing and says how to run here" {
  fake hostname
  fake ssh
  fake rsync
  FAKE_SSH_PREFLIGHT_STATUS=255 OSS_PLATFORM_SERVER=nonexistent.invalid run "$REPO_ROOT/scripts/sync-server.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot reach server 'nonexistent.invalid' over ssh."* ]]
  [[ "$output" == *"OSS_PLATFORM_SERVER=local"* ]]
  run grep -c '^rsync' "$CALLS"
  [ "$output" = "0" ]
}

@test "a busy server exits 75 before syncing" {
  fake hostname
  fake ssh
  fake rsync
  FAKE_SSH_PREFLIGHT_STATUS=75 run "$REPO_ROOT/scripts/sync-server.sh"
  [ "$status" -eq 75 ]
  [[ "$output" == *"another server recipe is still running on u-server"* ]]
  run grep -c '^rsync' "$CALLS"
  [ "$output" = "0" ]
}
