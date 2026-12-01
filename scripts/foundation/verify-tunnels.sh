#!/usr/bin/env bash
# Prove the workstation path end to end (design D9): deploy the probe on the server, fetch its
# health endpoint through a tunnel from this workstation, then close the tunnel and delete the
# probe, also after a failure or an interrupt. A [workstation] recipe.
#
# Usage: scripts/foundation/verify-tunnels.sh
# Environment: OSS_PLATFORM_SERVER; VERIFY_ROWS (see scripts/lib/report.sh)
# Output: one PASS or FAIL line per check, then a summary.
# Exit codes: 0 every check passed; 1 a check failed, or this machine runs the platform.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"

if run_here; then
  die "the tunnel path is checked from the workstation, but this machine runs the platform; run \`just verify-tunnels\` on your workstation"
fi
ports_load || die "the port registry is malformed (see above)"
PORT="$(ports_field probe workstation)"

# on_server <recipe>: run a server recipe through delegation. Nested scripts report no rows of
# their own (scripts/lib/report.sh), so VERIFY_ROWS is cleared for them.
on_server() {
  VERIFY_ROWS='' "$ROOT/scripts/on-server.sh" "$@"
}

probe_deleted=0
cleanup() {
  ((probe_deleted)) || on_server delete-probe >&2 ||
    warn "could not delete the probe on the server; run \`just delete-probe\`"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

tunnel_path() {
  local out status=0
  out="$(VERIFY_ROWS='' "$ROOT/scripts/foundation/open-tunnels.sh" --check --strict probe 2>&1)" || status=$?
  ((status == 0)) && return 0
  grep -E '^(FAIL |error: )' <<<"$out" || printf '%s\n' "$out"
  return 1
}

tunnel_closed() {
  if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
    printf 'something still listens on workstation port %s\n' "$PORT"
    return 1
  fi
  if pgrep -a -x ssh 2>/dev/null | grep -qF -- " 127.0.0.1:$PORT:127.0.0.1:"; then
    printf 'an ssh process still forwards port %s\n' "$PORT"
    return 1
  fi
}

check probe-deployed on_server deploy-probe
check tunnel-path tunnel_path
if on_server delete-probe >&2; then
  probe_deleted=1
fi
check probe-deleted test "$probe_deleted" = 1
check tunnel-closed tunnel_closed
report_exit
