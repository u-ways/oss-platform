#!/usr/bin/env bash
# Verify the team tenancy on the live cluster, read-only (design D16 of add-team-tenancy): one
# PASS, FAIL or SKIP line per stable check id (docs/team-tenancy.md), a v1 row per check when
# VERIFY_ROWS names a file, and proof that nothing changed. The checks live in verify_teams.py.
#
# Usage: scripts/team-tenancy/verify-teams.sh [check-id…]   (default: every check)
# Exit codes: 0 every check passed or skipped; 1 a check failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

require_cmd kubectl yq python3
require_cluster
load_versions TEAMS_CONTROLLER_IMAGE
exec env PYTHONPATH="$TT_CONTROLLER_DIR" python3 -B "$ROOT/scripts/team-tenancy/verify_teams.py" "$@"
