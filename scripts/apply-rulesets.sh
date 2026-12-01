#!/usr/bin/env bash
# Create or update the managed rulesets from .github/rulesets/*.json (design D10). A ruleset
# whose name exists on GitHub is updated by id; one that does not is created. Rulesets
# without the "Managed: " prefix are never touched, and nothing is ever deleted: a managed
# ruleset with no file only produces a warning. Running it twice leaves the same result.
#
# Usage: scripts/apply-rulesets.sh
# Environment: OSS_PLATFORM_REPO (owner/name; default: gh repo view); GH_TOKEN or a gh login
#   with administration rights on the repository
# Output: "created <name>" or "updated <name>" per file on stdout.
# Exit codes: 0 applied; 1 a file lacks the prefix, or gh failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh jq

files=("$ROOT"/.github/rulesets/*.json)
[[ -e "${files[0]}" ]] || die "no ruleset files in .github/rulesets/"
names=()
for file in "${files[@]}"; do
  name="$(jq -r '.name // ""' "$file")"
  [[ "$name" == "Managed: "* ]] ||
    die "${file#"$ROOT"/}: a managed ruleset's name must start with 'Managed: ' (found '$name')"
  names+=("$name")
done

repo="${OSS_PLATFORM_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
existing="$(gh api --paginate "repos/$repo/rulesets?includes_parents=false" | jq -s 'add // []')"

for i in "${!files[@]}"; do
  name="${names[$i]}"
  id="$(jq -r --arg name "$name" 'map(select(.name == $name)) | first | .id // empty' <<<"$existing")"
  if [[ -n "$id" ]]; then
    gh api --method PUT "repos/$repo/rulesets/$id" --input "${files[$i]}" >/dev/null
    printf 'updated %s\n' "$name"
  else
    gh api --method POST "repos/$repo/rulesets" --input "${files[$i]}" >/dev/null
    printf 'created %s\n' "$name"
  fi
done

while IFS= read -r name; do
  [[ " ${names[*]} " == *" $name "* ]] || warn "the managed ruleset '$name' has no file in .github/rulesets/; left unchanged"
done < <(jq -r '.[] | select(.name | startswith("Managed: ")) | .name' <<<"$existing")
