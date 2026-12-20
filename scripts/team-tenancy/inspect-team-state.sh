#!/usr/bin/env bash
# Read the published team source, controller pass and live inventory as JSON for the Teams API.
# No credentials, raw API responses or team member details leave the server.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "$0")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# == 0)) || die "usage: just inspect-team-state"
require_cmd kubectl python3
require_cluster
exec python3 -B "$ROOT/scripts/team-tenancy/team_state.py"
