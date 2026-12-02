#!/usr/bin/env bash
# Prove the team tenancy live with throwaway teams (design D16 of add-team-tenancy): a team appears
# and disappears within 30 s, drift is repaired, quotas follow, cells are isolated, the admission
# fences and every removal guard hold, ThunderID outages are isolated and the controller never
# overlaps itself. One PASS/FAIL line per stable check id (and a v1 row with VERIFY_ROWS); a
# finally block always restores the canonical snapshot and ThunderID. The steps live in
# test_team_tenancy.py.
#
# Usage: scripts/team-tenancy/test-team-tenancy.sh [--steps N[,N…]]   (default: every step)
# Exit codes: 0 every check passed; 1 a check failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

require_cmd kubectl yq python3
require_cluster
load_versions TEAMS_PROBE_IMAGE
exec env PYTHONPATH="$TT_CONTROLLER_DIR" python3 -B "$ROOT/scripts/team-tenancy/test_team_tenancy.py" "$@"
