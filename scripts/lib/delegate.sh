# shellcheck shell=bash
# Helpers for [server] recipes (design D3, D4). Source it after common.sh.
#
#   resolve_impl <root> <recipe> [--run <command> [<fixed-arg>…] --]
#       Set IMPL to the implementation of a server recipe: the --run command and its fixed
#       arguments, else scripts/<recipe>.sh, else the single scripts/*/<recipe>.sh. Set
#       IMPL_ARGC to the number of arguments the --run … -- part used. Print the reason to
#       stderr and return 1 when the implementation is missing, ambiguous or not executable.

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
