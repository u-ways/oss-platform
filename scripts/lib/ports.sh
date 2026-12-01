# shellcheck shell=bash
# The port registry, platform/foundation/ports.tsv (design D2, D15). Source it after
# common.sh. It sets no shell options.
#
#   OSS_PLATFORM_PORTS_FILE         another registry file (tests and --root checks only)
#   OSS_WORKSTATION_RESERVED_PORTS  workstation ports that no tunnel may use, separated by
#                                   spaces or commas (default: PORTS_RESERVED_DEFAULT)
#
#   PORTS_COLUMNS                   the nine column names, in file order
#   ports_load                      read the registry: skip blank and "#" lines, keep the
#                                   rows; print "<file>:<line>: …" to stderr and return 1
#                                   when a row does not have nine tab-separated fields
#   ports_rows [kind…]              print the rows, tab-separated, optionally of these kinds
#   ports_names [kind…]             print the row names, optionally of these kinds
#   ports_field <name> <column>     print one field of a row; return 1 for an unknown name
#   ports_default_names             print the names of the rows whose default is "yes"
#   ports_reserved                  print the reserved workstation ports, one per line
#   ports_url_host <url>            print the host of a URL (no scheme, port or path)

PORTS_COLUMNS=(name server node kind workstation default owner url check)
PORTS_RESERVED_DEFAULT="8080 8085 18080 18888 2222 4317 4318 3333 631"
PORTS_ROWS=()

ports_file() {
  # shellcheck disable=SC2153 # ROOT comes from common.sh
  printf '%s' "${OSS_PLATFORM_PORTS_FILE:-$ROOT/platform/foundation/ports.tsv}"
}

ports_load() {
  local file line n=0 status=0 fields=()
  file="$(ports_file)"
  PORTS_ROWS=()
  if [[ ! -f "$file" ]]; then
    printf '%s: the port registry is missing\n' "$file" >&2
    return 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ -z "${line//[[:space:]]/}" || "$line" == \#* ]] && continue
    IFS=$'\t' read -ra fields <<<"$line"
    if ((${#fields[@]} != ${#PORTS_COLUMNS[@]})) || [[ "$line" == *$'\t\t'* ]]; then
      printf '%s:%d: expected %d tab-separated fields (%s), found %d\n' \
        "${file#"$ROOT"/}" "$n" "${#PORTS_COLUMNS[@]}" "${PORTS_COLUMNS[*]}" "${#fields[@]}" >&2
      status=1
      continue
    fi
    PORTS_ROWS+=("$line")
  done <"$file"
  return "$status"
}

# _ports_column <column>: the 0-based index of a column name
_ports_column() {
  local i
  for i in "${!PORTS_COLUMNS[@]}"; do
    if [[ "${PORTS_COLUMNS[$i]}" == "$1" ]]; then
      printf '%d' "$i"
      return 0
    fi
  done
  printf 'unknown port registry column %s\n' "$1" >&2
  return 1
}

ports_rows() {
  local row kind want
  for row in "${PORTS_ROWS[@]}"; do
    if (($# == 0)); then
      printf '%s\n' "$row"
      continue
    fi
    IFS=$'\t' read -r _ _ _ kind _ <<<"$row"
    for want in "$@"; do
      if [[ "$kind" == "$want" ]]; then
        printf '%s\n' "$row"
        break
      fi
    done
  done
}

ports_names() {
  local row
  while IFS= read -r row; do
    [[ -n "$row" ]] && printf '%s\n' "${row%%$'\t'*}"
  done < <(ports_rows "$@")
}

ports_field() {
  local name=$1 index row fields=()
  index="$(_ports_column "$2")" || return 1
  for row in "${PORTS_ROWS[@]}"; do
    [[ "${row%%$'\t'*}" == "$name" ]] || continue
    IFS=$'\t' read -ra fields <<<"$row"
    printf '%s\n' "${fields[$index]}"
    return 0
  done
  printf 'no port registry row named %s\n' "$name" >&2
  return 1
}

ports_default_names() {
  local row fields=()
  for row in "${PORTS_ROWS[@]}"; do
    IFS=$'\t' read -ra fields <<<"$row"
    [[ "${fields[5]}" == yes ]] && printf '%s\n' "${fields[0]}"
  done
  return 0
}

ports_reserved() {
  local list="${OSS_WORKSTATION_RESERVED_PORTS-$PORTS_RESERVED_DEFAULT}" port
  for port in ${list//,/ }; do
    printf '%s\n' "$port"
  done
}

ports_url_host() {
  local rest="${1#*://}"
  rest="${rest%%/*}"
  printf '%s\n' "${rest%:*}"
}
