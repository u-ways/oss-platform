#!/usr/bin/env bash
# Sign in to the platform with occ from this workstation (design "occ and MCP" of
# add-openchoreo-core): install the pinned occ, check the tunnel, point occ at the API and start
# the PKCE sign-in in the browser.
#
# Usage: scripts/openchoreo/login-occ.sh   (run `just open-portal` in another terminal first)
# Exit codes: 0 signed in; 1 run where the platform lives, the tunnel is closed, or occ failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"

API=http://api.openchoreo.localhost:8180

(($# == 0)) || die "usage: login-occ.sh"
! run_here || die "run \`just login-occ\` on the workstation: it opens a browser and needs the tunnel"
"$ROOT/scripts/install-tools.sh" --quiet --link-user-bin occ
curl -fsS -o /dev/null --max-time 5 "$API/health" 2>/dev/null ||
  die "the API does not answer at $API/health; run \`just open-portal\` in another terminal first"
occ config controlplane update default --url "$API" >/dev/null
exec occ login
