#!/usr/bin/env bats
# Tests for scripts/openchoreo/verify-portal-access.sh: it opens its own tunnel through the
# foundation's tunnel script, checks the portal, the sign-in redirect, the issuer and the
# observer, and closes the tunnel. curl and the tunnel script are fakes.

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/openchoreo" "$COPY/scripts/foundation"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/delegate.sh" "$REPO_ROOT/scripts/lib/report.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/openchoreo/verify-portal-access.sh" "$COPY/scripts/openchoreo/"
  # Closing the fake also kills its sleep: an orphaned sleep would hold bats' output open for 30 s.
  printf '#!/usr/bin/env bash\necho "open-tunnels $*" >>"%s"\ntrap "kill \\$! 2>/dev/null; echo tunnel-closed >>%s; exit 0" TERM\nsleep 30 & wait\n' "$CALLS" "$CALLS" \
    >"$COPY/scripts/foundation/open-tunnels.sh"
  chmod +x "$COPY/scripts/foundation/open-tunnels.sh"
  fake hostname
  export OC_TUNNEL_WAIT=5
  export REDIRECT='http://thunder.openchoreo.localhost:8180/oauth2/authorize?response_type=code&redirect_uri=http%3A%2F%2Fopenchoreo.localhost%3A8180%2Fapi%2Fauth%2Fopenchoreo-auth%2Fhandler%2Fframe&scope=openid&client_id=openchoreo-backstage-client'
  fake curl 'url="${*: -1}"
case "$url" in
  *"/api/auth/openchoreo-auth/start"*) printf %s "$REDIRECT" ;;
  *"/.well-known/openid-configuration") printf "{\"issuer\":\"%s\"}" "${FAKE_ISSUER:-http://thunder.openchoreo.localhost:8180}" ;;
  *) if [[ " $* " == *" -w "* ]]; then printf 200; fi ;;
esac'
}

@test "every check passes through the tunnel, which is closed afterwards" {
  run "$COPY/scripts/openchoreo/verify-portal-access.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS portal"*"PASS sign-in-redirect"*"PASS issuer"*"PASS observer"* ]]
  grep -q '^open-tunnels openchoreo observer$' "$CALLS"
  grep -q '^tunnel-closed$' "$CALLS"
}

@test "a redirect with another redirect_uri fails" {
  export REDIRECT='http://thunder.openchoreo.localhost:8180/oauth2/authorize?redirect_uri=http%3A%2F%2Fopenchoreo.localhost%3A8080%2Fapi%2Fauth%2Fopenchoreo-auth%2Fhandler%2Fframe'
  run "$COPY/scripts/openchoreo/verify-portal-access.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL sign-in-redirect: the sign-in redirect does not carry redirect_uri=http://openchoreo.localhost:8180/api/auth/openchoreo-auth/handler/frame"* ]]
  grep -q '^tunnel-closed$' "$CALLS"
}

@test "a wrong issuer fails" {
  export FAKE_ISSUER="http://thunder.openchoreo.localhost:$((8000 + 80))"
  run "$COPY/scripts/openchoreo/verify-portal-access.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL issuer: the discovery issuer is '$FAKE_ISSUER'"* ]]
}

@test "refuses to run where the platform lives" {
  export FAKE_HOSTNAME=u-server
  run "$COPY/scripts/openchoreo/verify-portal-access.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just verify-portal-access` on the workstation'* ]]
  run ! grep -q '^open-tunnels' "$CALLS"
}
