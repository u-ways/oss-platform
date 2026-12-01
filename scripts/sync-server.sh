#!/usr/bin/env bash
# Copy this working tree to the server's working copy (design D4). Ignored files (.env,
# .tools/, agent state…) and .git never leave; files deleted here are deleted there; ignored
# files that exist only on the server are kept. The sync waits while a server recipe runs.
#
# Usage: scripts/sync-server.sh
# Environment: OSS_PLATFORM_SERVER, OSS_PLATFORM_REMOTE_DIR (see scripts/lib/delegate.sh)
# Exit codes: 0 synced, or nothing to do because server recipes run here; 75 another server
#   recipe is still running on the server; 1 the server cannot be reached or rsync failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/delegate.sh"

if run_here; then
  log "already on the server: nothing to sync"
  exit 0
fi
require_cmd ssh rsync

server="$OSS_PLATFORM_SERVER"
status=0
ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$server" \
  'mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock true' ||
  status=$?
case "$status" in
  0) ;;
  75) die 75 "another server recipe is still running on $server; try again when it finishes" ;;
  255)
    die "cannot reach server '$server' over ssh."$'\n'"Set OSS_PLATFORM_SERVER=local in .env to run server recipes here, or set it to your ssh host."
    ;;
  *) die "the preflight on server '$server' failed with status $status" ;;
esac

excludes="$(mktemp)"
trap 'rm -f "$excludes"' EXIT
write_personal_excludes "$excludes"
sync_rsync_args "$excludes"
status=0
rsync "${RSYNC_ARGS[@]}" "$ROOT/" "$server:$OSS_PLATFORM_REMOTE_DIR/" || status=$?
((status == 0)) || die "syncing to $server:$OSS_PLATFORM_REMOTE_DIR failed (rsync exit status $status)"
log "synced $ROOT to $server:$OSS_PLATFORM_REMOTE_DIR"
