#!/usr/bin/env bash
# Open ssh tunnels from the workstation to the platform's UIs (design D9): one ssh session, one
# "-L 127.0.0.1:<port>:127.0.0.1:<port>" forward per selected registry row, and no remote
# command. This is the only script in the repository that opens an ssh forward. A [workstation]
# recipe: it refuses to run where the platform lives.
#
# Usage: scripts/foundation/open-tunnels.sh [--print | --check [--strict]] [name…]
#   name      registry rows to forward (default: the rows whose default column is "yes")
#   --print   print the ssh command without checking for active listeners
#   --check   open the tunnels in the background, fetch each row's health-check URL through
#             them and close them again: PASS for HTTP 2xx or 3xx, FAIL for any other status,
#             "not installed" when the connection closes without a response (nothing listens
#             behind the server port yet), SKIP for a row without a health-check URL
#   --strict  with --check, count "not installed" as FAIL
# Environment: OSS_PLATFORM_SERVER (the ssh host); OSS_WORKSTATION_RESERVED_PORTS (see
#   scripts/lib/ports.sh); OPEN_TUNNELS_READY_TIMEOUT (seconds to wait for the forwards,
#   default 15)
# Exit codes: ssh's when the tunnels run in the foreground (Ctrl+C closes them); 0 or 1 for
#   --check; 1 for an unknown name, a reserved or busy port, or a run where the platform lives.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"

READY_TIMEOUT="${OPEN_TUNNELS_READY_TIMEOUT:-15}"

mode=open
strict=0
names=()
while (($#)); do
  case "$1" in
    --print) mode=print ;;
    --check) mode=check ;;
    --strict) strict=1 ;;
    -*) die "unknown option $1 (usage: open-tunnels.sh [--print | --check [--strict]] [name…])" ;;
    *) names+=("$1") ;;
  esac
  shift
done

if run_here; then
  die "tunnels are opened from the workstation, but this machine runs the platform (OSS_PLATFORM_SERVER=${OSS_PLATFORM_SERVER:-<empty>}); run \`just open-tunnels\` on your workstation"
fi
if command -v docker >/dev/null 2>&1 && [[ -n "$(docker ps -q --filter label=k3d.cluster=oss-platform 2>/dev/null || true)" ]]; then
  die "an oss-platform cluster runs on this machine, so its ports are already here; tunnels are for a workstation"
fi

ports_load || die "the port registry is malformed (see above)"
((${#names[@]} > 0)) || mapfile -t names < <(ports_default_names)
((${#names[@]} > 0)) || die "no registry row is marked as a default tunnel; name the rows to open"

mapfile -t reserved < <(ports_reserved)
forwards=()
local_ports=()
for name in "${names[@]}"; do
  ws="$(ports_field "$name" workstation 2>/dev/null)" ||
    die "unknown tunnel '$name' (rows: $(ports_rows | cut -f1 | paste -sd' ' -))"
  [[ "$ws" != - ]] || die "the registry row $name is not tunnelled (its workstation port is -)"
  server="$(ports_field "$name" server)"
  if [[ " ${reserved[*]} " == *" $ws "* ]]; then
    die "workstation port $ws ($name) is reserved on this workstation (OSS_WORKSTATION_RESERVED_PORTS)"
  fi
  if [[ "$mode" != print ]] && (exec 3<>"/dev/tcp/127.0.0.1/$ws") 2>/dev/null; then
    die "workstation port $ws ($name) is already in use; stop what listens there, or open other names"
  fi
  forwards+=(-L "127.0.0.1:$ws:127.0.0.1:$server")
  local_ports+=("$ws")
done

ssh_cmd=(ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3
  -o ControlMaster=no -o ControlPath=none)
[[ "$mode" != check ]] || ssh_cmd+=(-o BatchMode=yes)
ssh_cmd+=("${forwards[@]}" "$OSS_PLATFORM_SERVER")

if [[ "$mode" == print ]]; then
  printf '%q ' "${ssh_cmd[@]}"
  printf '\n'
  exit 0
fi

for name in "${names[@]}"; do
  printf '%-12s %s\n' "$name" "$(ports_field "$name" url)" >&2
done

if [[ "$mode" == open ]]; then
  log "tunnels to $OSS_PLATFORM_SERVER are open; press Ctrl+C to close them"
  exec "${ssh_cmd[@]}"
fi

# --check: run the session in the background, stop it with SIGTERM (a background job of a
# script ignores SIGINT), and always clean up.
errors="$(mktemp)"
ssh_pid=""
close_tunnels() {
  if [[ -n "$ssh_pid" ]] && kill -0 "$ssh_pid" 2>/dev/null; then
    kill -TERM "$ssh_pid" 2>/dev/null || true
    wait "$ssh_pid" 2>/dev/null || true
  fi
  rm -f "$errors"
}
trap close_tunnels EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"${ssh_cmd[@]}" 2>"$errors" &
ssh_pid=$!

deadline=$((SECONDS + READY_TIMEOUT))
for port in "${local_ports[@]}"; do
  until (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; do
    kill -0 "$ssh_pid" 2>/dev/null || die "ssh to $OSS_PLATFORM_SERVER exited: $(head -n1 "$errors")"
    ((SECONDS < deadline)) || die "the forward on 127.0.0.1:$port did not open within ${READY_TIMEOUT}s"
    sleep 0.2
  done
done

fail_with() {
  printf '%s\n' "$1"
  return 1
}

for name in "${names[@]}"; do
  url="$(ports_field "$name" check)"
  if [[ "$url" == - ]]; then
    skip_check "$name" "not checked: the registry row has no health-check URL yet"
    continue
  fi
  status=0
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null)" || status=$?
  if ((status == 0)) && [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
    check "$name" true
  elif ((status == 0)); then
    check "$name" fail_with "HTTP $code from $url"
  elif ((status == 52 || status == 56)); then
    reason="not installed: the connection to $url closed without an HTTP response (nothing listens behind server port $(ports_field "$name" server))"
    if ((strict)); then
      check "$name" fail_with "$reason"
    else
      warn_check "$name" fail_with "$reason"
    fi
  else
    check "$name" fail_with "curl exit status $status for $url"
  fi
done
report_exit
