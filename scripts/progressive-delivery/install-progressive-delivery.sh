#!/usr/bin/env bash
# Install or converge the whole progressive-delivery layer (design D13 of
# add-progressive-delivery): Argo Rollouts, then the platform objects that use it. It is the
# layer's step in `just create-platform`; running it again changes nothing.
#
# Usage: scripts/progressive-delivery/install-progressive-delivery.sh
# Exit codes: 0 installed; otherwise the failing step's status.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

(($# == 0)) || die "usage: install-progressive-delivery.sh"
"$ROOT/scripts/progressive-delivery/install-rollouts.sh"
"$ROOT/scripts/progressive-delivery/apply-rollout-service.sh"
log "progressive delivery is installed; check it with \`just verify-progressive-delivery\`"
