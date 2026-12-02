#!/usr/bin/env bash
# Seed the teams on a cluster with OpenChoreo installed (add-team-tenancy): install or converge the
# team layer, create the demo users, then publish teams/ and wait for the controller. The
# bring-up recipe (create-platform) runs it last.
#
# Usage: scripts/team-tenancy/seed-teams.sh
# Exit codes: 0 seeded; otherwise the failing step's status.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

(($# == 0)) || die "usage: seed-teams.sh"
for step in install-team-tenancy create-demo-users apply-teams; do
  log "==> $step"
  "$ROOT/scripts/team-tenancy/$step.sh"
done
