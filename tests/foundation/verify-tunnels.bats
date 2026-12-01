#!/usr/bin/env bats
# Tests for scripts/foundation/verify-tunnels.sh, run from a scratch checkout with a stub
# scripts/on-server.sh, the real open-tunnels.sh, a fake ssh that listens on the forwarded
# port, and a fake curl that answers FAKE_CODE.

load ../helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/scripts/foundation"
  cp "$REPO_ROOT"/scripts/lib/{common,delegate,ports,report}.sh "$CO/scripts/lib/"
  cp "$REPO_ROOT"/scripts/foundation/{verify-tunnels,open-tunnels}.sh "$CO/scripts/foundation/"
  printf '#!/usr/bin/env bash\necho "on-server $*" >>"$CALLS"\n' >"$CO/scripts/on-server.sh"
  chmod +x "$CO/scripts/on-server.sh"
  P="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  export OSS_PLATFORM_PORTS_FILE="$BATS_TEST_TMPDIR/ports.tsv"
  printf 'probe\t30000\t30000\tnodeport\t%s\tno\tadd-platform-foundation\thttp://127.0.0.1:%s/healthz\thttp://127.0.0.1:%s/healthz\n' \
    "$P" "$P" "$P" >"$OSS_PLATFORM_PORTS_FILE"
  fake hostname
  fake docker
  fake ssh 'for ((i = 1; i <= $#; i++)); do
  if [[ "${!i}" == -L ]]; then j=$((i + 1)); spec="${!j#127.0.0.1:}"; port="${spec%%:*}"; fi
done
echo $$ >"$BATS_TEST_TMPDIR/ssh.pid"
exec python3 -c "
import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((\"127.0.0.1\", int(sys.argv[1]))); s.listen(); time.sleep(600)
" "$port"'
  fake curl 'printf "%s" "${FAKE_CODE:-200}"'
}

teardown() {
  if [[ -f "$BATS_TEST_TMPDIR/ssh.pid" ]]; then kill "$(cat "$BATS_TEST_TMPDIR/ssh.pid")" 2>/dev/null || true; fi
}

verify_tunnels() {
  "$CO/scripts/foundation/verify-tunnels.sh"
}

@test "a probe that answers through the tunnel passes, and everything is closed afterwards" {
  run verify_tunnels
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS probe-deployed"*"PASS tunnel-path"*"PASS probe-deleted"*"PASS tunnel-closed"* ]]
  [ "$(grep '^on-server' "$CALLS")" = "$(printf 'on-server deploy-probe\non-server delete-probe')" ]
}

@test "when the check fails, the probe is deleted and the ssh process is stopped" {
  export FAKE_CODE=503
  run verify_tunnels
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL tunnel-path: FAIL probe: HTTP 503 from http://127.0.0.1:$P/healthz"* ]]
  [[ "$output" == *"PASS probe-deleted"*"PASS tunnel-closed"* ]]
  [ "$(grep '^on-server' "$CALLS" | tail -n1)" = "on-server delete-probe" ]
  pid="$(cat "$BATS_TEST_TMPDIR/ssh.pid")"
  run ! kill -0 "$pid"
}

@test "with VERIFY_ROWS set, the rows are exactly its four checks, none from the scripts it runs" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  run verify_tunnels
  [ "$status" -eq 0 ]
  [ "$(jq -r .check "$VERIFY_ROWS")" = "$(printf 'probe-deployed\ntunnel-path\nprobe-deleted\ntunnel-closed')" ]
  [[ "$output" != *"VERIFY_ROWS is not sent"* ]]
}

@test "it refuses to run where the platform lives, before deploying anything" {
  OSS_PLATFORM_SERVER=local run verify_tunnels
  [ "$status" -eq 1 ]
  [[ "$output" == *"the tunnel path is checked from the workstation"* ]]
  run ! grep -q '^on-server' "$CALLS"
}
