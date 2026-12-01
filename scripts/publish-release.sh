#!/usr/bin/env bash
# Publish the one draft release as the latest release (design D13). GitHub then creates its
# vX.Y.Z tag on the draft's target commit, and immutable releases lock the tag and assets.
# Publishing cannot be undone: a mistake is fixed by the next release.
#
# Usage: scripts/publish-release.sh
# Environment: GH_TOKEN (or a gh login) of a maintainer; GH_REPO (optional)
# Exit codes: 0 published; 1 there is not exactly one draft, or gh failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh

drafts="$(gh release list --limit 1000 --json tagName,isDraft --jq '.[] | select(.isDraft) | .tagName')"
read -ra tags <<<"$(printf '%s' "$drafts" | tr '\n' ' ')"
if ((${#tags[@]} != 1)); then
  die "expected exactly one draft release, found ${#tags[@]}${tags[*]:+: ${tags[*]}}"
fi

gh release edit "${tags[0]}" --draft=false --latest >/dev/null
log "published ${tags[0]}"
