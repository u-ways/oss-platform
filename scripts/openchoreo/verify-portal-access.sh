#!/usr/bin/env bash
# Prove the workstation path to the platform (design "Verification, workstation" of
# add-openchoreo-core): open the portal and observer tunnels, check the portal, its sign-in
# redirect, the identity issuer and the observer, then close the tunnels.
#
# Usage: scripts/openchoreo/verify-portal-access.sh
# Output: one PASS or FAIL line per check (scripts/lib/report.sh).
# Exit codes: 0 every check passed; 1 a check failed, the tunnel did not open, or run where
#   the platform lives.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"

PORTAL=http://openchoreo.localhost:8180
THUNDER=http://thunder.openchoreo.localhost:8180
OBSERVER=http://observer.openchoreo.localhost:11080
REDIRECT_URI="$PORTAL/api/auth/openchoreo-auth/handler/frame"
TUNNEL_WAIT="${OC_TUNNEL_WAIT:-15}"

(($# == 0)) || die "usage: verify-portal-access.sh"
! run_here || die "run \`just verify-portal-access\` on the workstation: it proves the tunnel path"

TUNNEL_PID=""
close_tunnel() {
  if [[ -n "$TUNNEL_PID" ]]; then
    kill "$TUNNEL_PID" 2>/dev/null || true
    wait "$TUNNEL_PID" 2>/dev/null || true
  fi
}
trap close_tunnel EXIT
trap 'exit 130' INT TERM

VERIFY_ROWS='' "$ROOT/scripts/foundation/open-tunnels.sh" openchoreo observer >/dev/null 2>&1 &
TUNNEL_PID=$!
deadline=$((SECONDS + TUNNEL_WAIT))
until curl -s -o /dev/null --max-time 2 "$PORTAL/" && curl -s -o /dev/null --max-time 2 "$OBSERVER/health"; do
  kill -0 "$TUNNEL_PID" 2>/dev/null || die "the tunnel exited; run \`just open-tunnels openchoreo observer\` to see why"
  ((SECONDS < deadline)) || die "the tunnel did not open ports 8180 and 11080 within ${TUNNEL_WAIT}s"
  sleep 1
done

portal() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$PORTAL/")"
  [[ "$code" == 200 ]] || {
    echo "$PORTAL/ answers $code"
    return 1
  }
}

sign_in_redirect() {
  local location
  location="$(curl -s -o /dev/null -w '%{redirect_url}' --max-time 10 "$PORTAL/api/auth/openchoreo-auth/start?env=development")"
  [[ "$location" == "$THUNDER/oauth2/authorize?"* ]] || {
    echo "the sign-in start redirects to '${location%%\?*}', not $THUNDER/oauth2/authorize"
    return 1
  }
  [[ "$location" == *"redirect_uri=$(jq -rn --arg u "$REDIRECT_URI" '$u | @uri')&"* || "$location" == *"redirect_uri=$(jq -rn --arg u "$REDIRECT_URI" '$u | @uri')" ]] || {
    echo "the sign-in redirect does not carry redirect_uri=$REDIRECT_URI"
    return 1
  }
}

issuer() {
  local got
  got="$(curl -s --max-time 10 "$THUNDER/.well-known/openid-configuration" | jq -r '.issuer // empty')"
  [[ "$got" == "$THUNDER" ]] || {
    echo "the discovery issuer is '$got', not $THUNDER"
    return 1
  }
}

observer() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$OBSERVER/health")"
  [[ "$code" == 200 ]] || {
    echo "$OBSERVER/health answers $code"
    return 1
  }
}

check portal portal
check sign-in-redirect sign_in_redirect
check issuer issuer
check observer observer
close_tunnel
TUNNEL_PID=""
report_exit
