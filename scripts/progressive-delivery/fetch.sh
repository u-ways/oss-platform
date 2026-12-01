#!/usr/bin/env bash
# Download Argo Rollouts' release manifests for ARGO_ROLLOUTS_VERSION (design D6 of
# add-progressive-delivery) into the cache outside the repository, and verify each against its
# SHA-256 pin before moving it into place. A cached file that matches is not downloaded again; one
# that does not is replaced. A download that does not match leaves no file and is named with both
# digests, so nothing unverified is ever rendered or applied.
#
# Usage: scripts/progressive-delivery/fetch.sh
# Environment: ARGO_ROLLOUTS_RELEASES_URL (default
#   https://github.com/argoproj/argo-rollouts/releases/download; tests use a local file server),
#   XDG_CACHE_HOME, OSS_PLATFORM_VERSIONS_FILE (tests)
# Output: one line per file on stderr ("cached" or "downloaded"), the cache folder on stdout.
# Exit codes: 0 both files verified; 1 a pin is missing, a download failed or a checksum differs.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

(($# == 0)) || die "usage: fetch.sh"
load_versions ARGO_ROLLOUTS_VERSION ARGO_ROLLOUTS_INSTALL_YAML_SHA256 ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256
require_cmd curl sha256sum
base="${ARGO_ROLLOUTS_RELEASES_URL:-https://github.com/argoproj/argo-rollouts/releases/download}"
cache="$(rollouts_cache)"
mkdir -p "$cache"
tmp=""
trap 'if [[ -n "$tmp" ]]; then rm -f "$tmp"; fi' EXIT

# fetch_one <file> <pinned sha256>
fetch_one() {
  local file=$1 want=$2 got
  if [[ -f "$cache/$file" ]]; then
    got="$(sha256sum "$cache/$file" | cut -d' ' -f1)"
    if [[ "$got" == "$want" ]]; then
      log "cached $file ($ARGO_ROLLOUTS_VERSION)"
      return 0
    fi
    warn "the cached $file has SHA-256 $got, not the pinned $want; downloading it again"
    rm -f "$cache/$file"
  fi
  tmp="$(mktemp "$cache/.$file.XXXXXX")"
  curl -fsSL --retry 3 --max-time 120 -o "$tmp" "$base/v$ARGO_ROLLOUTS_VERSION/$file" ||
    die "cannot download $file for Argo Rollouts v$ARGO_ROLLOUTS_VERSION from $base"
  got="$(sha256sum "$tmp" | cut -d' ' -f1)"
  if [[ "$got" != "$want" ]]; then
    rm -f "$tmp"
    die "checksum mismatch for $file (Argo Rollouts v$ARGO_ROLLOUTS_VERSION): expected $want, got $got; nothing was kept"
  fi
  mv "$tmp" "$cache/$file"
  tmp=""
  log "downloaded $file ($ARGO_ROLLOUTS_VERSION)"
}

fetch_one install.yaml "$ARGO_ROLLOUTS_INSTALL_YAML_SHA256"
fetch_one dashboard-install.yaml "$ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256"
printf '%s\n' "$cache"
