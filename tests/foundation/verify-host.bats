#!/usr/bin/env bats
# Tests for scripts/foundation/verify-host.sh, with fake docker, ss, sysctl and df, and fake
# pinned tools in a scratch tool store.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  load_versions K3D_VERSION KUBECTL_VERSION HELM_VERSION
  pinned k3d "$K3D_VERSION" "$(printf 'k3d version v%s\nk3s version v1.35.5-k3s1 (default)' "$K3D_VERSION")"
  pinned kubectl "$KUBECTL_VERSION" "Client Version: v$KUBECTL_VERSION"
  pinned helm "$HELM_VERSION" "v$HELM_VERSION+g8346aaa"
  fake docker 'case "$*" in
  "info --format {{.ServerVersion}}") echo "${FAKE_DOCKER_VERSION:-29.9.2}" ;;
  "info --format {{.DockerRootDir}}") echo /var/lib/docker ;;
  "ps --filter label=k3d.cluster=oss-platform --format {{.Ports}}") printf "%b\n" "${FAKE_OURS:-}" ;;
  "ps --format "*) printf "%b\n" "${FAKE_CONTAINERS:-}" ;;
esac'
  fake ss
  fake sysctl
  fake df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 1 1 %s 1%% /\n" "${FAKE_DF_KIB:-912680550}"'
  export VERIFY_HOST_MEMINFO="$BATS_TEST_TMPDIR/meminfo" VERIFY_HOST_BTF="$BATS_TEST_TMPDIR/vmlinux"
  printf 'MemTotal:       28950000 kB\n' >"$VERIFY_HOST_MEMINFO"
  : >"$VERIFY_HOST_BTF"
}

# pinned <tool> <version> <output>: a fake tool in the store, linked on PATH
pinned() {
  local dir="$OSS_PLATFORM_HOME/tools/$1/$2"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$3" >"$dir/$1"
  chmod +x "$dir/$1"
  ln -sfn "$dir/$1" "$BATS_TEST_TMPDIR/bin/$1"
}

verify_host() {
  "$REPO_ROOT/scripts/foundation/verify-host.sh"
}

@test "a healthy host prints only PASS lines and exits 0" {
  run verify_host
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS docker" ]
  [ "${lines[1]}" = "PASS tools" ]
  [ "${lines[2]}" = "PASS inotify" ]
  [ "${lines[3]}" = "PASS ports" ]
  [ "${lines[4]}" = "PASS disk" ]
  [ "${lines[5]}" = "PASS disk-headroom" ]
  [ "${lines[6]}" = "PASS memory" ]
  [ "${lines[7]}" = "PASS btf" ]
  [ "${lines[8]}" = "8 passed, 0 failed" ]
}

@test "a registry port held by another container fails and names it" {
  export FAKE_SS_OUTPUT="LISTEN 0 4096 127.0.0.1:3000 0.0.0.0:*"
  export FAKE_CONTAINERS='grafana-old\t127.0.0.1:3000->3000/tcp'
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL ports: port 3000 is taken by container grafana-old"* ]]
}

@test "a registry port held by a visible process names the process" {
  export FAKE_SS_OUTPUT='LISTEN 0 128 0.0.0.0:8180 0.0.0.0:* users:(("python3",pid=4242,fd=3))'
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL ports: port 8180 is taken by process python3 (pid 4242)"* ]]
}

@test "registry ports held by the oss-platform cluster pass" {
  FAKE_SS_OUTPUT="$(printf 'LISTEN 0 4096 127.0.0.1:6550 0.0.0.0:*\nLISTEN 0 4096 127.0.0.1:30000 0.0.0.0:*')"
  export FAKE_SS_OUTPUT
  export FAKE_OURS='127.0.0.1:30000->30000/tcp, 127.0.0.1:6550->6443/tcp'
  run verify_host
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS ports"* ]]
}

@test "a helm or kubectl that reports another version fails, names both versions and the fix" {
  pinned helm "$HELM_VERSION" "v4.3.0+gabcdef0"
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL tools: helm reports version 4.3.0, but $HELM_VERSION is pinned; run \`just setup-server\`"* ]]

  pinned helm "$HELM_VERSION" "v$HELM_VERSION+g8346aaa"
  mkdir -p "$BATS_TEST_TMPDIR/system"
  printf '#!/usr/bin/env bash\necho "Client Version: v1.37.1"\n' >"$BATS_TEST_TMPDIR/system/kubectl"
  chmod +x "$BATS_TEST_TMPDIR/system/kubectl"
  rm "$BATS_TEST_TMPDIR/bin/kubectl"
  PATH="$BATS_TEST_TMPDIR/bin:$BATS_TEST_TMPDIR/system:$PATH" run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL tools: kubectl: $BATS_TEST_TMPDIR/system/kubectl resolves to $BATS_TEST_TMPDIR/system/kubectl (version 1.37.1), not the pinned $KUBECTL_VERSION in the tool store; run \`just setup-server\`"* ]]
}

@test "missing kernel BTF is a warning that names the runtime-security layer" {
  rm "$VERIFY_HOST_BTF"
  run verify_host
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN btf: $VERIFY_HOST_BTF is missing: the runtime-security layer"* ]]
  [[ "${lines[-1]}" == "7 passed, 0 failed, 1 warned" ]]
}

@test "low inotify limits fail" {
  export FAKE_INOTIFY_INSTANCES=128 FAKE_INOTIFY_WATCHES=8192
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL inotify: fs.inotify.max_user_instances is 128; the cluster needs at least 512"* ]]
}

@test "a Docker server older than 28 fails and says why" {
  export FAKE_DOCKER_VERSION=27.5.1
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL docker: Docker server 27.5.1 is older than 28; before 28.0, other hosts on the local network can reach ports published on 127.0.0.1"* ]]
}

@test "Docker 28.0 passes" {
  export FAKE_DOCKER_VERSION=28.0.0
  run verify_host
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS docker" ]
}

@test "unreachable Docker fails" {
  fake docker 'echo "Cannot connect to the Docker daemon" >&2; exit 1'
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL docker: docker info failed: Cannot connect to the Docker daemon"* ]]
}

@test "under 20 GiB free fails, under 50 GiB warns" {
  export FAKE_DF_KIB=$((30 * 1048576))
  run verify_host
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS disk"* ]]
  [[ "$output" == *"WARN disk-headroom: 30 GiB free for Docker (/var/lib/docker); the full platform wants 50 GiB"* ]]
  export FAKE_DF_KIB=$((10 * 1048576))
  run verify_host
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL disk: 10 GiB free for Docker (/var/lib/docker); the cluster needs at least 20 GiB"* ]]
}

@test "under 16 GiB of memory warns" {
  printf 'MemTotal:        8000000 kB\n' >"$VERIFY_HOST_MEMINFO"
  run verify_host
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN memory: 7 GiB of memory; the full platform wants 16 GiB"* ]]
}
