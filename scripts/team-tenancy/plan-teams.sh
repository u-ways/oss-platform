#!/usr/bin/env bash
# Preview what publishing teams/ would do (add-team-tenancy), without changing anything: render
# and validate the files, then run the controller's planner inside its pod (it holds the
# read-only Kubernetes and ThunderID access) on the rendered snapshot from stdin: kubectl exec -i,
# no shell and no TTY. Prints the snapshot hash and + create, ! change, - remove, = deferral, hold
# or block lines.
#
# Usage: scripts/team-tenancy/plan-teams.sh
# Exit codes: 0 planned; 1 invalid or empty teams, no controller, or the planner failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 0)) || die "usage: plan-teams.sh"
require_cmd kubectl yq python3
rendered="$(tt_render)" || die "the team files are not valid"
require_cluster
kubectl -n "$TT_NS" get deployment teams-controller >/dev/null 2>&1 || die "the teams controller is not installed; run \`just install-team-tenancy\`"
printf '%s\n' "$rendered" |
  kubectl -n "$TT_NS" exec -i deployment/teams-controller -c controller -- python -B -m teams_controller plan --source -
