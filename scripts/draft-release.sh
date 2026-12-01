#!/usr/bin/env bash
# Replace every draft release with one draft for the next version (design D13), targeting the
# pushed commit, with notes that GitHub generates from merged pull requests
# (.github/release.yml groups them). CI runs it on every push to main.
#
# Usage: scripts/draft-release.sh
# Environment: GH_TOKEN (or a gh login) with contents: write; GITHUB_SHA (the target;
#   default HEAD); GH_REPO (optional, otherwise gh reads the git remote)
# Exit codes: 0 drafted; non-zero when gh, git or the version computation fails.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh git
cd "$ROOT"

next="$("$ROOT/scripts/next-version.sh")"
target="${GITHUB_SHA:-$(git rev-parse HEAD)}"

drafts="$(gh release list --limit 1000 --json tagName,isDraft --jq '.[] | select(.isDraft) | .tagName')"
for draft in $drafts; do
  gh release delete "$draft" --yes
  log "deleted the draft $draft"
done

gh release create "$next" --draft --title "$next" --target "$target" --generate-notes >/dev/null
log "drafted $next targeting $target"
