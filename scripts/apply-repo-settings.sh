#!/usr/bin/env bash
# Apply .github/repository.json to the repository (design D11), in dependency order:
# Dependabot alerts, Dependabot security updates, the repository settings (merge buttons,
# secret scanning, description…), topics, labels, the default workflow token, and immutable
# releases, which are then read back and must report enabled. Every call is idempotent.
#
# Usage: scripts/apply-repo-settings.sh
# Environment: OSS_PLATFORM_REPO (owner/name; default: gh repo view); GH_TOKEN or a gh login
#   with administration rights on the repository
# Exit codes: 0 applied; 1 gh failed, or immutable releases did not read back as enabled.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh jq

settings="$ROOT/.github/repository.json"
repo="${OSS_PLATFORM_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"

# toggle <key> <endpoint>: PUT the endpoint when the key is true, DELETE it otherwise
toggle() {
  if [[ "$(jq -r ".$1" "$settings")" == true ]]; then
    gh api --method PUT "repos/$repo/$2" --silent
  else
    gh api --method DELETE "repos/$repo/$2" --silent
  fi
  log "$1: $(jq -r ".$1" "$settings")"
}

toggle vulnerability_alerts vulnerability-alerts
toggle automated_security_fixes automated-security-fixes

jq '.repository' "$settings" | gh api --method PATCH "repos/$repo" --input - --silent
log "repository settings applied"

jq '{names: .topics}' "$settings" | gh api --method PUT "repos/$repo/topics" --input - --silent
log "topics: $(jq -r '.topics | join(", ")' "$settings")"

while IFS= read -r label; do
  name="$(jq -r .name <<<"$label")"
  if gh api "repos/$repo/labels/$name" --silent 2>/dev/null; then
    jq '{color, description}' <<<"$label" | gh api --method PATCH "repos/$repo/labels/$name" --input - --silent
  else
    jq '{name, color, description}' <<<"$label" | gh api --method POST "repos/$repo/labels" --input - --silent
  fi
  log "label: $name"
done < <(jq -c '.labels // [] | .[]' "$settings")

jq '.actions_workflow_permissions' "$settings" |
  gh api --method PUT "repos/$repo/actions/permissions/workflow" --input - --silent
log "workflow token: $(jq -r '.actions_workflow_permissions.default_workflow_permissions' "$settings")"

toggle immutable_releases immutable-releases
want="$(jq -r '.immutable_releases' "$settings")"
got="$(gh api "repos/$repo/immutable-releases" --jq '.enabled')"
[[ "$got" == "$want" ]] ||
  die "immutable releases read back as enabled=$got, expected $want; switch them in the repository's settings"
log "immutable releases: enabled=$got"
