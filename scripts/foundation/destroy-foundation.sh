#!/usr/bin/env bash
# Remove everything the foundation created on the server, then prove that none of it remains
# (design D13). A [server] recipe: it runs on the server.
#
# It runs delete-cluster, removes the pulled k3s, k3d-proxy and k3d-tools images (unless a
# container still uses one, which is reported as kept), and removes the foundation's files from
# the state directory. bootstrap's server lock (server.lock) stays there, because the running
# recipe holds it. With --tools it also removes the six foundation tools from the tool store
# and their links in this checkout's .tools/bin and in ~/.local/bin, where only links into the
# tool store are removed. just is never removed; `just setup-server` reinstalls the tools.
#
# Usage: scripts/foundation/destroy-foundation.sh [--tools]
# Output: one PASS, WARN, SKIP or FAIL line per item, then a summary.
# Exit codes: 0 nothing of the foundation remains (kept images and tools are warnings);
#   1 something could not be removed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

FOUNDATION_TOOLS=(k3d kubectl helm kubectl-argo-rollouts gator occ)
LOCK_FILE=server.lock

tools=0
case "${1:-}" in
  '') ;;
  --tools) tools=1 ;;
  *) die "usage: destroy-foundation.sh [--tools]" ;;
esac

load_versions K3S_IMAGE K3D_VERSION
ports_load || die "the port registry is malformed (see above)"
IMAGES=("$K3S_IMAGE" "ghcr.io/k3d-io/k3d-proxy:$K3D_VERSION" "ghcr.io/k3d-io/k3d-tools:$K3D_VERSION")

delete_cluster() {
  local out status=0
  out="$("$ROOT/scripts/foundation/delete-cluster.sh" 2>&1)" || status=$?
  ((status == 0)) && return 0
  grep -E '^(FAIL |error: )' <<<"$out" || printf '%s\n' "$out"
  return 1
}

no_listeners() {
  local open=() port left=()
  mapfile -t open < <(ss -ltnH 2>/dev/null | awk '{ n = split($4, a, ":"); print a[n] }' | sort -u)
  while IFS= read -r port; do
    if [[ " ${open[*]} " == *" $port "* ]]; then left+=("$port"); fi
  done < <(ports_rows | cut -f2)
  ((${#left[@]} == 0)) || {
    printf 'registry ports still listening: %s\n' "${left[*]}"
    return 1
  }
}

# repository <image reference>: the repository part, as Docker lists it (no docker.io/)
repository() {
  local ref="${1%@*}"
  [[ "${ref##*/}" == *:* ]] && ref="${ref%:*}"
  ref="${ref#docker.io/}"
  printf '%s' "${ref#library/}"
}

# remove_image <reference>: print why when it is kept, and fail when it cannot be removed
remove_image() {
  local ref=$1 id repo users refs=() r out
  if ! out="$(docker image inspect -f '{{.Id}}' "$ref" 2>&1)"; then
    [[ "$out" == *"No such image"* ]] && return 0
    printf 'cannot inspect %s: %s\n' "$ref" "$out"
    return 1
  fi
  id=$out
  users="$(docker ps -a -q | while read -r c; do docker inspect -f '{{.Name}} {{.Image}}' "$c"; done |
    awk -v id="$id" '$2 == id { sub(/^\//, "", $1); print $1 }' | paste -sd' ' -)"
  if [[ -n "$users" ]]; then
    printf 'kept %s: used by container(s) %s\n' "$ref" "$users"
    return 2
  fi
  repo="$(repository "$ref")"
  read -ra refs < <(docker image inspect -f '{{range .RepoTags}}{{.}} {{end}}{{range .RepoDigests}}{{.}} {{end}}' "$id")
  for r in "${refs[@]}"; do
    [[ "$(repository "$r")" == "$repo" ]] || continue
    docker rmi "$r" >/dev/null 2>&1 || true
  done
  if docker image inspect "$id" >/dev/null 2>&1; then
    printf 'kept %s: it is also tagged as %s\n' "$ref" \
      "$(docker image inspect -f '{{range .RepoTags}}{{.}} {{end}}' "$id" 2>/dev/null || echo 'another reference')"
    return 2
  fi
}

remove_state() {
  local entry left=()
  [[ -d "$OSS_STATE_DIR" ]] || return 0
  for entry in "$OSS_STATE_DIR"/* "$OSS_STATE_DIR"/.[!.]*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    [[ "${entry##*/}" == "$LOCK_FILE" ]] && continue
    rm -rf "$entry"
  done
  rmdir "$OSS_STATE_DIR" 2>/dev/null || true
  for entry in "$OSS_STATE_DIR"/* "$OSS_STATE_DIR"/.[!.]*; do
    [[ -e "$entry" && "${entry##*/}" != "$LOCK_FILE" ]] && left+=("${entry##*/}")
  done
  ((${#left[@]} == 0)) || {
    printf '%s still holds %s\n' "$OSS_STATE_DIR" "${left[*]}"
    return 1
  }
}

# remove_tool <tool>: the store directory and the links into it; print a link it kept
remove_tool() {
  local tool=$1 link kept=()
  rm -rf "${OSS_PLATFORM_HOME:?}/tools/$tool"
  for link in "$ROOT/.tools/bin/$tool" "$HOME/.local/bin/$tool"; do
    if [[ -L "$link" && "$(readlink "$link")" == "$OSS_PLATFORM_HOME"/* ]]; then
      rm -f "$link"
    elif [[ -e "$link" || -L "$link" ]]; then
      kept+=("$link")
    fi
  done
  [[ ! -e "$OSS_PLATFORM_HOME/tools/$tool" ]] || {
    printf 'cannot remove %s\n' "$OSS_PLATFORM_HOME/tools/$tool"
    return 1
  }
  ((${#kept[@]} == 0)) || {
    printf 'removed from the store; kept %s, which oss-platform did not install\n' "${kept[*]}"
    return 2
  }
}

# report_item <name> <function> <argument>: PASS, WARN for status 2 (kept), FAIL otherwise
report_item() {
  local name=$1 out status=0
  shift
  out="$("$@" 2>&1)" || status=$?
  case "$status" in
    0) check "$name" true ;;
    2) warn_check "$name" fail_with "$out" ;;
    *) check "$name" fail_with "$out" ;;
  esac
}

fail_with() {
  printf '%s\n' "$1"
  return 1
}

log "== deleting the cluster (delete-cluster)"
check cluster delete_cluster
check listeners no_listeners
for image in "${IMAGES[@]}"; do
  report_item "image $(repository "$image")" remove_image "$image"
done
check state remove_state
if ((tools)); then
  for tool in "${FOUNDATION_TOOLS[@]}"; do
    report_item "tool $tool" remove_tool "$tool"
  done
else
  skip_check tools "kept ${FOUNDATION_TOOLS[*]}; rerun with --tools to remove them"
fi
report_exit
