#!/usr/bin/env bash
# Check the server's prerequisites for the k3d cluster (design D14). A [server] recipe: it runs
# on the server. WARN lines are prerequisites of later layers and never fail the run.
#
# Usage: scripts/foundation/verify-host.sh
# Checks: docker (reachable, server version 28 or later), tools (k3d, kubectl and helm pinned),
#   inotify (512 instances, 524288 watches), ports (every registry server port free or held by
#   the oss-platform cluster), disk (FAIL below 20 GiB free for Docker, WARN below 50 GiB),
#   memory (WARN below 16 GiB) and btf (WARN without kernel BTF).
# Environment: VERIFY_HOST_MEMINFO and VERIFY_HOST_BTF replace /proc/meminfo and
#   /sys/kernel/btf/vmlinux (tests only).
# Output: one PASS, WARN or FAIL line per check, then a summary.
# Exit codes: 0 no check failed; 1 a check failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/tools.sh
source "$ROOT/scripts/lib/tools.sh"

# Before Engine 28.0, hosts on the server's network segment can reach ports published on
# 127.0.0.1, which breaks the loopback-only rule (ADR 004).
DOCKER_MIN_MAJOR=28
INOTIFY_INSTANCES_MIN=512
INOTIFY_WATCHES_MIN=524288
DISK_FAIL_GIB=20
DISK_WARN_GIB=50
MEMORY_WARN_GIB=16
MEMINFO="${VERIFY_HOST_MEMINFO:-/proc/meminfo}"
BTF="${VERIFY_HOST_BTF:-/sys/kernel/btf/vmlinux}"

load_versions K3D_VERSION KUBECTL_VERSION HELM_VERSION
ports_load || die "the port registry is malformed (see above)"

check_docker() {
  local version
  if ! version="$(docker info --format '{{.ServerVersion}}' 2>&1)"; then
    printf 'docker info failed: %s\n' "$version"
    return 1
  fi
  if [[ ! "$version" =~ ^([0-9]+)\. ]] || ((BASH_REMATCH[1] < DOCKER_MIN_MAJOR)); then
    printf 'Docker server %s is older than %s; before 28.0, other hosts on the local network can reach ports published on 127.0.0.1\n' "$version" "$DOCKER_MIN_MAJOR"
    return 1
  fi
}

check_tools() {
  local tool status=0
  for tool in k3d kubectl helm; do
    pinned_tool_check "$tool" || status=1
  done
  return "$status"
}

check_inotify() {
  local instances watches status=0
  instances="$(sysctl -n fs.inotify.max_user_instances 2>/dev/null || echo 0)"
  watches="$(sysctl -n fs.inotify.max_user_watches 2>/dev/null || echo 0)"
  if ((instances < INOTIFY_INSTANCES_MIN)); then
    printf 'fs.inotify.max_user_instances is %s; the cluster needs at least %s\n' "$instances" "$INOTIFY_INSTANCES_MIN"
    status=1
  fi
  if ((watches < INOTIFY_WATCHES_MIN)); then
    printf 'fs.inotify.max_user_watches is %s; the cluster needs at least %s\n' "$watches" "$INOTIFY_WATCHES_MIN"
    status=1
  fi
  return "$status"
}

# holder <port> <ss -ltnpH output>: who listens on the port, as far as this user can see
holder() {
  local port=$1 listeners=$2 name process
  name="$(docker ps --format '{{.Names}}	{{.Ports}}' 2>/dev/null | awk -F'\t' -v p=":$port->" 'index($2, p) { print $1; exit }')"
  if [[ -n "$name" ]]; then
    printf 'container %s' "$name"
    return 0
  fi
  process="$(awk -v p=":$port" '{ n = split($4, a, ":"); if (":" a[n] == p && match($0, /users:\(\("[^"]+",pid=[0-9]+/)) { s = substr($0, RSTART + 9, RLENGTH - 9); sub(/",pid=/, " (pid ", s); print s ")"; exit } }' <<<"$listeners")"
  if [[ -n "$process" ]]; then
    printf 'process %s' "$process"
  else
    printf 'a process this user cannot see (sudo ss -ltnp shows it)'
  fi
}

check_ports() {
  local listeners ours port status=0 open=()
  listeners="$(ss -ltnpH 2>/dev/null || true)"
  mapfile -t open < <(awk '{ n = split($4, a, ":"); print a[n] }' <<<"$listeners" | sort -u)
  ours="$(docker ps --filter "label=k3d.cluster=oss-platform" --format '{{.Ports}}' 2>/dev/null || true)"
  while IFS= read -r port; do
    [[ " ${open[*]} " == *" $port "* ]] || continue
    [[ "$ours" == *":$port->"* ]] && continue
    printf 'port %s is taken by %s\n' "$port" "$(holder "$port" "$listeners")"
    status=1
  done < <(ports_rows | cut -f2)
  return "$status"
}

# disk_free_gib: whole GiB free on the file system that holds Docker's data
disk_free_gib() {
  local root kib
  root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
  [[ -n "$root" ]] || root=/var/lib/docker
  kib="$(df -Pk "$root" 2>/dev/null | awk 'NR == 2 { print $4 }')"
  [[ "$kib" =~ ^[0-9]+$ ]] || return 1
  printf '%s %s\n' "$((kib / 1048576))" "$root"
}

check_disk() {
  local free root
  read -r free root < <(disk_free_gib) || {
    printf 'cannot read the free space for Docker\n'
    return 1
  }
  if ((free < DISK_FAIL_GIB)); then
    printf '%s GiB free for Docker (%s); the cluster needs at least %s GiB\n' "$free" "$root" "$DISK_FAIL_GIB"
    return 1
  fi
}

check_disk_headroom() {
  local free root
  read -r free root < <(disk_free_gib) || return 0
  if ((free < DISK_WARN_GIB)); then
    printf '%s GiB free for Docker (%s); the full platform wants %s GiB\n' "$free" "$root" "$DISK_WARN_GIB"
    return 1
  fi
}

check_memory() {
  local kib
  kib="$(awk '/^MemTotal:/ { print $2 }' "$MEMINFO" 2>/dev/null || true)"
  [[ "$kib" =~ ^[0-9]+$ ]] || {
    printf 'cannot read MemTotal from %s\n' "$MEMINFO"
    return 1
  }
  if ((kib / 1048576 < MEMORY_WARN_GIB)); then
    printf '%s GiB of memory; the full platform wants %s GiB\n' "$((kib / 1048576))" "$MEMORY_WARN_GIB"
    return 1
  fi
}

check_btf() {
  if [[ ! -e "$BTF" ]]; then
    printf '%s is missing: the runtime-security layer (Falco'"'"'s modern eBPF probe) needs kernel BTF\n' "$BTF"
    return 1
  fi
}

check docker check_docker
check tools check_tools
check inotify check_inotify
check ports check_ports
check disk check_disk
warn_check disk-headroom check_disk_headroom
warn_check memory check_memory
warn_check btf check_btf
report_exit
