#!/usr/bin/env bash
# Re-vendor OpenChoreo's default types and traits from a release tag (design D10 of
# add-openchoreo-core): a shallow clone of the tag into a temporary directory, the ten files
# copied byte for byte, SHA256SUMS rewritten. Review the diff and NOTICE afterwards.
#
# Usage: scripts/openchoreo/update-openchoreo-defaults.sh <tag>   (for example v1.3.4)
# Environment: OC_UPSTREAM_REPO overrides the repository URL (tests only).
# Exit codes: 0 updated; 1 a usage error, run where the platform lives, the clone failed or a
#   file is missing at the tag.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

REPO="${OC_UPSTREAM_REPO:-https://github.com/openchoreo/openchoreo.git}"
SOURCE=samples/getting-started

(($# == 1)) && [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: update-openchoreo-defaults.sh <tag like v1.3.4>"
! run_here || die "run \`just update-openchoreo-defaults\` on the workstation: it changes the working tree you commit from"
tag=$1
require_cmd git sha256sum
dest="$OC_DIR/defaults/upstream"
mapfile -t files < <(sed -n 's/^[0-9a-f]\{64\}  \(.*\)$/\1/p' "$dest/SHA256SUMS")
((${#files[@]} > 0)) || die "no files listed in $dest/SHA256SUMS"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$tag" "$REPO" "$tmp/openchoreo" ||
  die "cannot clone $REPO at $tag"
for file in "${files[@]}"; do
  [[ -f "$tmp/openchoreo/$SOURCE/$file" ]] || die "$SOURCE/$file does not exist at $tag"
done
for file in "${files[@]}"; do
  mkdir -p "$(dirname "$dest/$file")"
  cp "$tmp/openchoreo/$SOURCE/$file" "$dest/$file"
done
{
  sed -n '/^#/p' "$dest/SHA256SUMS" | sed "s/^# tag: .*/# tag: $tag/"
  (cd "$dest" && sha256sum "${files[@]}")
} >"$tmp/SHA256SUMS"
mv "$tmp/SHA256SUMS" "$dest/SHA256SUMS"
log "vendored ${#files[@]} files from $SOURCE at $tag; review \`git diff\` and the NOTICE entries"
