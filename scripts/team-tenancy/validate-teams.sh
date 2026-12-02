#!/usr/bin/env bash
# Validate the team files (design D12 of add-team-tenancy) against both the controller's model
# (with the file-name, extension, subfolder and duplicate rules) and the published JSON Schema
# teams/team.schema.json, with check-jsonschema from tools/.venv. A folder without team files is
# valid ("no teams"); only publishing refuses one.
#
# Usage: scripts/team-tenancy/validate-teams.sh [teams-dir]   (default: teams/)
# Exit codes: 0 every file is valid; 1 a file breaks a rule (named with its field on stderr), or
#   check-jsonschema is missing (run `just install-tools`).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# <= 1)) || die "usage: validate-teams.sh [teams-dir]"
dir="${1:-$TT_TEAMS_DIR}"
schema="$ROOT/teams/team.schema.json"
checker="${TT_CHECK_JSONSCHEMA:-$ROOT/tools/.venv/bin/check-jsonschema}"
[[ -x "$checker" ]] || die "check-jsonschema not found at $checker; run \`just install-tools\`"

status=0
tt_render --validate "$dir" || status=1
mapfile -t files < <(find "$dir" -maxdepth 1 -name '*.yaml' -type f | LC_ALL=C sort)
if ((${#files[@]} > 0)); then
  if ! out="$("$checker" --schemafile "$schema" "${files[@]}" 2>&1)"; then
    printf '%s\n' "$out" | sed 's/^/error: schema: /' >&2
    status=1
  fi
fi
exit "$status"
