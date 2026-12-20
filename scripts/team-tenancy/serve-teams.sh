#!/usr/bin/env bash
# Run the Teams API and view locally. The server's working copy is replaced at every sync.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"

! run_here || die 'run just serve-teams on the workstation where the team files live'
require_cmd python3 git yq just
unset TEAMS_DIR TT_CHECK_JSONSCHEMA GH_TOKEN GITHUB_TOKEN OSP_OPENCHOREO_TOKEN
exec python3 -B "$ROOT/scripts/team-tenancy/serve_teams.py" "$@"
