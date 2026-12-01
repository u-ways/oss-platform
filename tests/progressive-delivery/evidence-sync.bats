#!/usr/bin/env bats
# The drill's evidence survives a sync (task 9.7 of add-progressive-delivery): .evidence/ is
# ignored, and bootstrap's rsync flags (sync_rsync_args, --delete-after with the .gitignore
# filter) keep ignored files that exist only on the server.

load ../helpers

setup() {
  common_setup
  SRC="$BATS_TEST_TMPDIR/src"
  DST="$BATS_TEST_TMPDIR/dst"
  mkdir -p "$SRC" "$DST/.evidence/progressive-delivery"
  cp "$REPO_ROOT/.gitignore" "$SRC/"
  printf 'hello\n' >"$SRC/README.md"
  make_repo "$SRC"
  printf '# Canary drill: rollout-drill (passed)\n' >"$DST/.evidence/progressive-delivery/20261201T230000Z.md"
  printf 'stale\n' >"$DST/stale.txt"
}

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

@test ".evidence/ is ignored by git" {
  run git -C "$REPO_ROOT" check-ignore -q .evidence/progressive-delivery/x.md
  [ "$status" -eq 0 ]
}

@test "the server's evidence files are still there after a sync that deletes other server-only files" {
  run local_sync
  [ "$status" -eq 0 ]
  [ -f "$DST/.evidence/progressive-delivery/20261201T230000Z.md" ]
  [ ! -e "$DST/stale.txt" ]
  [ -f "$DST/README.md" ]
}
