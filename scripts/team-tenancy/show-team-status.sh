#!/usr/bin/env bash
# Show the teams controller's last pass (add-team-tenancy): the observed snapshot hash, the age
# and outcome of the last pass, the ThunderID state, each team's state and any blocked removal.
# Runs the controller's own status command in its pod (no shell, no TTY).
#
# Usage: scripts/team-tenancy/show-team-status.sh [--json]
# Exit codes: 0 shown; 1 no controller, or no pass has finished yet.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

args=()
case "${1:-}" in
  "") ;;
  --json) args=(--json) ;;
  *) die "usage: show-team-status.sh [--json]" ;;
esac
require_cmd kubectl
require_cluster
kubectl -n "$TT_NS" get deployment teams-controller >/dev/null 2>&1 || die "the teams controller is not installed; run \`just install-team-tenancy\`"
kubectl -n "$TT_NS" exec deployment/teams-controller -c controller -- python -B -m teams_controller status "${args[@]}"
