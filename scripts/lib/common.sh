# shellcheck shell=bash
# Shared helpers for every script. Source it; it sets no shell options.
#
#   ROOT                       the repository's top level (found from this file, so it also
#                              works in the server's copy, which has no .git)
#   OSS_PLATFORM_HOME          the shared tool store (default ~/.local/share/oss-platform)
#   log <message…>             a line on stderr
#   warn <message…>            "warning: …" on stderr
#   die [status] <message…>    "error: …" on stderr, then exit with status (default 1)
#   require_cmd <cmd>…         die naming every command that is not on PATH
#   load_versions [KEY…]       source versions.env with set -a; die naming any listed key
#                              that is unset or empty. OSS_PLATFORM_VERSIONS_FILE overrides
#                              the file (tests only).

# shellcheck disable=SC2034 # used by the scripts that source this file
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
: "${OSS_PLATFORM_HOME:=${XDG_DATA_HOME:-$HOME/.local/share}/oss-platform}"
export OSS_PLATFORM_HOME

log() {
  printf '%s\n' "$*" >&2
}

warn() {
  printf 'warning: %s\n' "$*" >&2
}

die() {
  local status=1
  if [[ $# -gt 1 && "$1" =~ ^[0-9]+$ ]]; then
    status=$1
    shift
  fi
  printf 'error: %s\n' "$*" >&2
  exit "$status"
}

require_cmd() {
  local cmd missing=()
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if ((${#missing[@]} > 0)); then
    die "missing command(s): ${missing[*]}"
  fi
}

load_versions() {
  local file="${OSS_PLATFORM_VERSIONS_FILE:-$ROOT/versions.env}" key
  [[ -f "$file" ]] || die "versions file not found: $file"
  set -a
  # shellcheck source=versions.env
  source "$file"
  set +a
  for key in "$@"; do
    [[ -n "${!key:-}" ]] || die "missing $key in $file"
  done
}
