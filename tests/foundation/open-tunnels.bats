#!/usr/bin/env bats
# Tests for scripts/foundation/open-tunnels.sh. Each case uses a scratch registry whose
# workstation ports are free on this machine. The fake ssh listens on every forwarded local
# port (with python3) until it is stopped, and the fake curl answers per URL from $CURL_MAP
# ("<url> <http code> <curl exit status>" lines).

load ../helpers

setup() {
  common_setup
  export OSS_PLATFORM_PORTS_FILE="$BATS_TEST_TMPDIR/ports.tsv"
  P1="$(free_port)"
  P2="$(free_port)"
  P3="$(free_port)"
  P4="$(free_port)"
  row ui-a "$P1" 30031 nodeport "$P1" yes add-platform-foundation "http://localhost:$P1" "http://127.0.0.1:$P1/ok"
  row ui-b "$P2" "$P2" loadbalancer "$P2" yes add-platform-foundation "http://b.openchoreo.localhost:$P2" "http://127.0.0.1:$P2/err"
  row ui-c "$P3" 30032 nodeport "$P3" no add-platform-foundation "http://localhost:$P3" "http://127.0.0.1:$P3/none"
  row ui-d "$P4" 30033 nodeport "$P4" no add-platform-foundation "http://localhost:$P4" -
  row api 6550 6443 kube-api - no add-platform-foundation https://127.0.0.1:6550 -
  export OSS_WORKSTATION_RESERVED_PORTS="8080 631"
  fake hostname
  fake docker
  fake ssh 'ports=()
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  if [[ "${args[i]}" == -L ]]; then spec="${args[i + 1]#127.0.0.1:}"; ports+=("${spec%%:*}"); fi
done
echo $$ >"$BATS_TEST_TMPDIR/ssh.pid"
exec python3 -c "
import socket, sys, time
held = []
for port in sys.argv[1:]:
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((\"127.0.0.1\", int(port)))
    s.listen()
    held.append(s)
time.sleep(600)
" "${ports[@]}"'
  export CURL_MAP="$BATS_TEST_TMPDIR/curl-map"
  printf 'http://127.0.0.1:%s/ok 200 0\nhttp://127.0.0.1:%s/err 500 0\nhttp://127.0.0.1:%s/none 000 52\n' "$P1" "$P2" "$P3" >"$CURL_MAP"
  fake curl 'url="${*: -1}"
read -r _ code rc < <(grep -F "$url " "$CURL_MAP")
printf "%s" "$code"
exit "$rc"'
}

teardown() {
  if [[ -n "${LISTENER:-}" ]]; then kill "$LISTENER" 2>/dev/null || true; fi
  if [[ -f "$BATS_TEST_TMPDIR/ssh.pid" ]]; then kill "$(cat "$BATS_TEST_TMPDIR/ssh.pid")" 2>/dev/null || true; fi
}

# free_port: a TCP port nothing listens on right now
free_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# row <nine fields>: append a row to the scratch registry
row() {
  local IFS=$'\t'
  printf '%s\n' "$*" >>"$OSS_PLATFORM_PORTS_FILE"
}

open_tunnels() {
  "$REPO_ROOT/scripts/foundation/open-tunnels.sh" "$@"
}

@test "with no names the default rows are forwarded, each on the same port" {
  run open_tunnels --print
  [ "$status" -eq 0 ]
  [[ "$output" == *" -L 127.0.0.1:$P1:127.0.0.1:$P1 -L 127.0.0.1:$P2:127.0.0.1:$P2 u-server "* ]]
  [[ "$output" != *":$P3:"* ]]
}

@test "names select rows, and an unknown name fails" {
  run open_tunnels --print ui-c
  [ "$status" -eq 0 ]
  [[ "$output" == *" -L 127.0.0.1:$P3:127.0.0.1:$P3 u-server "* ]]
  [[ "$output" != *":$P1:"* ]]
  run open_tunnels --print nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown tunnel 'nonesuch' (rows: ui-a ui-b ui-c ui-d api)"* ]]
}

@test "a row that is not tunnelled is refused" {
  run open_tunnels --print api
  [ "$status" -eq 1 ]
  [[ "$output" == *"the registry row api is not tunnelled"* ]]
}

@test "the command keeps the forwards out of any multiplexed master and runs nothing remotely" {
  run open_tunnels --print
  [ "$status" -eq 0 ]
  [[ "$output" == "ssh -N -T "* ]]
  [[ "$output" == *"-o ExitOnForwardFailure=yes"* ]]
  [[ "$output" == *"-o ControlMaster=no"* ]]
  [[ "$output" == *"-o ControlPath=none"* ]]
  [[ "$output" == *" u-server " ]]
}

@test "a reserved workstation port is refused, also one added through the environment" {
  sed -i "s/^ui-c\t$P3\t30032\tnodeport\t$P3/ui-c\t$P3\t30032\tnodeport\t8080/" "$OSS_PLATFORM_PORTS_FILE"
  run open_tunnels --print ui-c
  [ "$status" -eq 1 ]
  [[ "$output" == *"workstation port 8080 (ui-c) is reserved on this workstation"* ]]
  OSS_WORKSTATION_RESERVED_PORTS="$P1" run open_tunnels --print ui-a
  [ "$status" -eq 1 ]
  [[ "$output" == *"workstation port $P1 (ui-a) is reserved"* ]]
}

@test "a port held by a real local listener is refused before ssh starts" {
  python3 -c "import socket, time; s = socket.socket(); s.bind(('127.0.0.1', $P1)); s.listen(); time.sleep(60)" &
  LISTENER=$!
  for _ in $(seq 50); do (exec 3<>"/dev/tcp/127.0.0.1/$P1") 2>/dev/null && break; sleep 0.1; done
  run open_tunnels --print ui-a
  [ "$status" -eq 0 ]
  [[ "$output" == *" -L 127.0.0.1:$P1:127.0.0.1:$P1 "* ]]
  run open_tunnels ui-a
  [ "$status" -eq 1 ]
  [[ "$output" == *"workstation port $P1 (ui-a) is already in use"* ]]
  run ! grep -q '^ssh' "$CALLS"
}

@test "it refuses to run where the platform lives" {
  OSS_PLATFORM_ON_SERVER=1 run open_tunnels --print
  [ "$status" -eq 1 ]
  [[ "$output" == *"tunnels are opened from the workstation, but this machine runs the platform"* ]]
  OSS_PLATFORM_SERVER=local run open_tunnels --print
  [ "$status" -eq 1 ]
  FAKE_HOSTNAME=u-server run open_tunnels --print
  [ "$status" -eq 1 ]
  FAKE_DOCKER_OUTPUT=0123456789ab run open_tunnels --print
  [ "$status" -eq 1 ]
  [[ "$output" == *"an oss-platform cluster runs on this machine"* ]]
}

@test "--check maps 200 to PASS, 500 to FAIL, a closed connection to not installed and - to not checked" {
  run open_tunnels --check ui-a ui-b ui-c ui-d
  [ "$status" -eq 1 ]
  [[ "$output" == *"PASS ui-a"* ]]
  [[ "$output" == *"FAIL ui-b: HTTP 500 from http://127.0.0.1:$P2/err"* ]]
  [[ "$output" == *"WARN ui-c: not installed: the connection to http://127.0.0.1:$P3/none closed without an HTTP response"* ]]
  [[ "$output" == *"SKIP ui-d: not checked"* ]]
  grep -q -- '-o BatchMode=yes' "$CALLS"
}

@test "--check exits 0 when a UI is only not installed, and --strict turns that into FAIL" {
  run open_tunnels --check ui-a ui-c
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN ui-c: not installed"* ]]
  run open_tunnels --check --strict ui-a ui-c
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL ui-c: not installed"* ]]
}

@test "--check closes the tunnels afterwards" {
  run open_tunnels --check ui-a
  [ "$status" -eq 0 ]
  pid="$(cat "$BATS_TEST_TMPDIR/ssh.pid")"
  run ! kill -0 "$pid"
  run ! bash -c "exec 3<>/dev/tcp/127.0.0.1/$P1" 2>/dev/null
}
