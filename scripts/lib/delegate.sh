# shellcheck shell=bash
# Helpers for [server] recipes (design D3, D4). Source it after common.sh.
#
# Settings (from the environment or .env):
#   OSS_PLATFORM_SERVER      ssh host of the server; default u-server; empty or "local" runs
#                            server recipes on this machine
#   OSS_PLATFORM_REMOTE_DIR  the server's working copy, relative to the remote home
#                            (default oss-platform)
#   OSS_PLATFORM_ON_SERVER   1 inside a delegated run (set by on-server.sh)
#   OSS_PLATFORM_LOCKED      1 when this process tree already holds the server lock
#   OSS_PLATFORM_LOCK_WAIT   seconds a local lock waits (default 900; tests shorten it)
#
#   server_host              the host part of OSS_PLATFORM_SERVER (no user@, no domain)
#   run_here                 true when server recipes run on this machine (rules in D3)
#   take_server_lock         hold ~/.local/state/oss-platform/server.lock on fd 9, or exit 75
#   take_workstation_lock    hold the workstation's per-server lock on fd 9, or exit 75
#   write_personal_excludes <file>
#                            git's global excludes file and info/exclude as rsync rules,
#                            without comments and without "!" lines (each one warned about)
#   sync_rsync_args <excludes-file>
#                            set RSYNC_ARGS to the flags every sync uses
#   resolve_impl <root> <recipe> [--run <command> [<fixed-arg>…] --]
#       Set IMPL to the implementation of a server recipe: the --run command and its fixed
#       arguments, else scripts/<recipe>.sh, else the single scripts/*/<recipe>.sh. Set
#       IMPL_ARGC to the number of arguments the --run … -- part used. Print the reason to
#       stderr and return 1 when the implementation is missing, ambiguous or not executable.

: "${OSS_PLATFORM_SERVER=u-server}"
: "${OSS_PLATFORM_REMOTE_DIR:=oss-platform}"
LOCK_WAIT="${OSS_PLATFORM_LOCK_WAIT:-900}"

server_host() {
  local host="${OSS_PLATFORM_SERVER#*@}"
  printf '%s\n' "${host%%.*}"
}

this_host() {
  local host
  host="$(hostname -s 2>/dev/null || uname -n)"
  printf '%s\n' "${host%%.*}"
}

run_here() {
  [[ "${OSS_PLATFORM_ON_SERVER:-}" == 1 ]] && return 0
  [[ -z "$OSS_PLATFORM_SERVER" || "$OSS_PLATFORM_SERVER" == local ]] && return 0
  [[ "$(this_host)" == "$(server_host)" ]]
}

take_server_lock() {
  local dir="$HOME/.local/state/oss-platform"
  mkdir -p "$dir"
  exec 9>"$dir/server.lock"
  flock -E 75 -w "$LOCK_WAIT" 9 ||
    die 75 "another server recipe is still running on $(this_host); try again when it finishes"
}

take_workstation_lock() {
  local file
  file="${XDG_RUNTIME_DIR:-/tmp}/oss-platform-$(server_host).lock"
  exec 9>"$file"
  flock -E 75 -w "$LOCK_WAIT" 9 ||
    die 75 "another server recipe from this machine is still running on $(server_host); try again when it finishes"
}

write_personal_excludes() {
  local out=$1 global info file line n
  global="$(git config --path --get core.excludesFile 2>/dev/null || true)"
  [[ -n "$global" ]] || global="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  # shellcheck disable=SC2153 # ROOT comes from common.sh
  info="$(git -C "$ROOT" rev-parse --path-format=absolute --git-path info/exclude 2>/dev/null || true)"
  : >"$out"
  for file in "$global" "$info"; do
    [[ -n "$file" && -f "$file" ]] || continue
    n=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      n=$((n + 1))
      [[ -z "${line//[[:space:]]/}" || "$line" == \#* ]] && continue
      if [[ "$line" == '!'* ]]; then
        warn "$file:$n: skipping '$line': the sync cannot honour negations"
        continue
      fi
      printf '%s\n' "$line" >>"$out"
    done <"$file"
  done
}

sync_rsync_args() {
  # shellcheck disable=SC2034 # read by the caller
  RSYNC_ARGS=(
    -az --delete-after
    "--rsync-path=mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock rsync"
    --exclude=/.git "--exclude-from=$1" "--filter=:- .gitignore"
    -e "ssh -o BatchMode=yes"
  )
}

# shellcheck disable=SC2034 # IMPL and IMPL_ARGC are read by the caller
resolve_impl() {
  local root=$1 recipe=$2 candidates=() used
  shift 2
  IMPL=()
  IMPL_ARGC=0
  if [[ "${1:-}" == --run ]]; then
    shift
    used=1
    while (($#)) && [[ "$1" != -- ]]; do
      IMPL+=("$1")
      used=$((used + 1))
      shift
    done
    if (($# == 0)); then
      printf 'server recipe %s: --run needs a closing --\n' "$recipe" >&2
      return 1
    fi
    if ((${#IMPL[@]} == 0)); then
      printf 'server recipe %s: --run needs a command\n' "$recipe" >&2
      return 1
    fi
    if [[ "${IMPL[0]}" == scripts/* && ! (-f "$root/${IMPL[0]}" && -x "$root/${IMPL[0]}") ]]; then
      printf 'server recipe %s: %s is not an executable file\n' "$recipe" "${IMPL[0]}" >&2
      return 1
    fi
    IMPL_ARGC=$((used + 1))
    return 0
  fi

  if [[ -e "$root/scripts/$recipe.sh" ]]; then
    candidates=("scripts/$recipe.sh")
  else
    mapfile -t candidates < <(cd "$root" && compgen -G "scripts/*/$recipe.sh" | LC_ALL=C sort)
  fi
  if ((${#candidates[@]} == 0)); then
    printf 'server recipe %s: no implementation; expected scripts/%s.sh or scripts/<capability>/%s.sh\n' \
      "$recipe" "$recipe" "$recipe" >&2
    return 1
  fi
  if ((${#candidates[@]} > 1)); then
    printf 'server recipe %s: ambiguous implementation: %s\n' "$recipe" "${candidates[*]}" >&2
    return 1
  fi
  if [[ ! (-f "$root/${candidates[0]}" && -x "$root/${candidates[0]}") ]]; then
    printf 'server recipe %s: %s is not an executable file\n' "$recipe" "${candidates[0]}" >&2
    return 1
  fi
  IMPL=("${candidates[0]}")
}
