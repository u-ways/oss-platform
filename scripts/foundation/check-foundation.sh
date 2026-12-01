#!/usr/bin/env bash
# Offline consistency checks of the platform foundation (design D14). They read only files in
# the repository and the installer's --print-keys output, so they need no cluster and no server.
#
# Usage: scripts/foundation/check-foundation.sh [--root <dir>] [check…]
#   --root <dir>  check another tree with the same layout (tests); default: this repository
#   check         run only these checks (default: all of them, in the order of CHECKS)
# Output: "PASS <check>" or "FAIL <check>: <first problem>" per check, the other problems
#   indented on stderr, then a summary line.
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"

CHECKS=(pins installer-keys kubectl-skew)

# Contract C0: every foundation pin, the bare versions among them, and the image pins.
FOUNDATION_KEYS=(
  K3D_VERSION K3D_SHA256_LINUX_AMD64 KUBECTL_VERSION KUBECTL_SHA256_LINUX_AMD64
  HELM_VERSION HELM_SHA256_LINUX_AMD64 ARGO_ROLLOUTS_VERSION
  KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64 GATEKEEPER_VERSION GATOR_SHA256_LINUX_AMD64
  OPENCHOREO_VERSION OCC_SHA256_LINUX_AMD64 K3S_IMAGE PROBE_IMAGE
)
BARE_VERSION_KEYS=(K3D_VERSION KUBECTL_VERSION HELM_VERSION ARGO_ROLLOUTS_VERSION GATEKEEPER_VERSION OPENCHOREO_VERSION)
IMAGE_KEYS=(K3S_IMAGE PROBE_IMAGE)
# CLIs that share their controller's version (design D7)
declare -A SHARED_VERSION=([kubectl-argo-rollouts]=ARGO_ROLLOUTS_VERSION [gator]=GATEKEEPER_VERSION [occ]=OPENCHOREO_VERSION)

root="$ROOT"
selected=()
while (($#)); do
  case "$1" in
    --root)
      (($# >= 2)) || die "--root needs a directory"
      root="$(cd "$2" && pwd -P)"
      shift
      ;;
    -*) die "unknown option $1" ;;
    *) selected+=("$1") ;;
  esac
  shift
done
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
for c in "${selected[@]}"; do
  [[ " ${CHECKS[*]} " == *" $c "* ]] || die "unknown check '$c' (checks: ${CHECKS[*]})"
done

VERSIONS_FILE="$root/versions.env"

# V[key]=value for every KEY=value line of versions.env, without sourcing it
declare -A V=()
if [[ -f "$VERSIONS_FILE" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
    value="${BASH_REMATCH[2]}"
    value="${value#\"}"
    V[${BASH_REMATCH[1]}]="${value%\"}"
  done <"$VERSIONS_FILE"
fi

# image_tag <repo:tag@sha256:…>: the tag part
image_tag() {
  local ref="${1%@*}"
  printf '%s' "${ref##*:}"
}

# minor_of <version or tag>: "1.36" for 1.36.6, v1.36.6 or v1.36.6-k3s1
minor_of() {
  [[ "$1" =~ ^v?([0-9]+)\.([0-9]+)\. ]] || return 1
  printf '%s.%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

check_pins() {
  local key value status=0
  [[ -f "$VERSIONS_FILE" ]] || {
    printf 'versions.env is missing\n'
    return 1
  }
  for key in "${FOUNDATION_KEYS[@]}"; do
    if [[ -z "${V[$key]:-}" ]]; then
      printf 'versions.env: missing %s\n' "$key"
      status=1
    fi
  done
  for key in "${BARE_VERSION_KEYS[@]}"; do
    value="${V[$key]:-}"
    if [[ -n "$value" && ! "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf 'versions.env: %s=%s must be a bare version N.N.N, without a leading v\n' "$key" "$value"
      status=1
    fi
  done
  for key in "${IMAGE_KEYS[@]}"; do
    value="${V[$key]:-}"
    if [[ -n "$value" && ! "$value" =~ ^[^@[:space:]]+:[^@:/[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
      printf 'versions.env: %s=%s must be <repository>:<tag>@sha256:<64 hex digits>\n' "$key" "$value"
      status=1
    fi
  done
  for key in "${!V[@]}"; do
    if [[ "$key" == *_SHA256_* && ! "${V[$key]}" =~ ^[0-9a-f]{64}$ ]]; then
      printf 'versions.env: %s must be 64 lower-case hex digits (got %s characters)\n' "$key" "${#V[$key]}"
      status=1
    fi
    if [[ "$key" == *_LINUX_X86_64 ]]; then
      printf 'versions.env: %s uses the suffix _LINUX_X86_64; the installer looks up _LINUX_AMD64\n' "$key"
      status=1
    fi
  done
  return "$status"
}

check_installer_keys() {
  local out tool vkey pin_key key status=0
  declare -A seen=()
  if ! out="$(OSS_PLATFORM_VERSIONS_FILE="$VERSIONS_FILE" "$ROOT/scripts/install-tools.sh" --print-keys server 2>&1)"; then
    printf 'install-tools.sh --print-keys server failed: %s\n' "$out"
    return 1
  fi
  while read -r tool vkey pin_key; do
    seen[$tool]=1
    if [[ -z "${V[$vkey]:-}" ]]; then
      printf '%s: the installer reads %s, which versions.env does not set\n' "$tool" "$vkey"
      status=1
    fi
    if [[ -z "${V[$pin_key]:-}" ]]; then
      printf '%s: the installer reads %s, which versions.env does not set\n' "$tool" "$pin_key"
      status=1
    fi
    if [[ -n "${SHARED_VERSION[$tool]:-}" && "$vkey" != "${SHARED_VERSION[$tool]}" ]]; then
      printf '%s: reads %s; it must share %s through %s_VERSION_KEY\n' \
        "$tool" "$vkey" "${SHARED_VERSION[$tool]}" "$(upper "$tool")"
      status=1
    fi
  done <<<"$out"
  for tool in "${!SHARED_VERSION[@]}"; do
    if [[ -z "${seen[$tool]:-}" ]]; then
      printf 'TOOLS_SERVER lacks %s\n' "$tool"
      status=1
    fi
    key="$(upper "$tool")_VERSION"
    if [[ -n "${V[$key]+set}" ]]; then
      printf 'versions.env sets %s; %s shares %s through %s_VERSION_KEY instead\n' \
        "$key" "$tool" "${SHARED_VERSION[$tool]}" "$(upper "$tool")"
      status=1
    fi
  done
  return "$status"
}

upper() {
  local key=${1^^}
  printf '%s' "${key//-/_}"
}

check_kubectl_skew() {
  local kubectl="${V[KUBECTL_VERSION]:-}" image="${V[K3S_IMAGE]:-}" tag want got
  [[ -n "$kubectl" && -n "$image" ]] || {
    printf 'versions.env needs KUBECTL_VERSION and K3S_IMAGE\n'
    return 1
  }
  tag="$(image_tag "$image")"
  want="$(minor_of "$tag")" || {
    printf 'cannot read a Kubernetes version from the K3S_IMAGE tag %s\n' "$tag"
    return 1
  }
  got="$(minor_of "$kubectl")" || {
    printf 'cannot read a version from KUBECTL_VERSION=%s\n' "$kubectl"
    return 1
  }
  if [[ "$got" != "$want" ]]; then
    printf 'KUBECTL_VERSION %s (minor %s) differs from the K3S_IMAGE tag %s (minor %s)\n' "$kubectl" "$got" "$tag" "$want"
    return 1
  fi
}

for c in "${selected[@]}"; do
  check "$c" "check_${c//-/_}"
done
report_exit
