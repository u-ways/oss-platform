#!/usr/bin/env bash
# Print the port registry (platform/foundation/ports.tsv): every host port the cluster
# publishes, the workstation port that tunnels it and the URL to open there. Read-only, apart
# from --update-docs, which rewrites the generated table in docs/access.md.
#
# Usage: scripts/foundation/show-ports.sh [--markdown | --update-docs]
#   (no option)    an aligned table for the terminal
#   --markdown     the Markdown table that docs/access.md holds between its markers
#   --update-docs  replace the block between "<!-- ports:start -->" and "<!-- ports:end -->"
#                  in docs/access.md with the Markdown table
# Environment: OSS_PLATFORM_PORTS_FILE (see scripts/lib/ports.sh)
# Exit codes: 0 printed or updated; 1 the registry is malformed, docs/access.md lacks the
#   markers, or an unknown option was given.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"

DOC="$ROOT/docs/access.md"
START='<!-- ports:start -->'
END='<!-- ports:end -->'

table() {
  local row name server node kind ws default owner url check
  printf '%-15s %-6s %-6s %-12s %-11s %-7s %-25s %s\n' \
    NAME SERVER NODE KIND WORKSTATION DEFAULT OWNER URL
  while IFS=$'\t' read -r name server node kind ws default owner url check; do
    printf '%-15s %-6s %-6s %-12s %-11s %-7s %-25s %s\n' \
      "$name" "$server" "$node" "$kind" "$ws" "$default" "$owner" "$url"
  done < <(ports_rows)
}

markdown() {
  local name server node kind ws default owner url check
  printf '| Name | Server port | Node port | Kind | Workstation port | Default tunnel | Owner | URL | Health check |\n'
  printf '| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n'
  while IFS=$'\t' read -r name server node kind ws default owner url check; do
    [[ "$check" == - ]] || check="\`$check\`"
    # shellcheck disable=SC2016 # the backticks are Markdown code spans, not expansions
    printf '| `%s` | %s | %s | %s | %s | %s | `%s` | `%s` | %s |\n' \
      "$name" "$server" "$node" "$kind" "$ws" "$default" "$owner" "$url" "$check"
  done < <(ports_rows)
}

# tmp is global, so the EXIT trap can still remove it after update_docs returns
tmp=""
update_docs() {
  local block
  [[ -f "$DOC" ]] || die "${DOC#"$ROOT"/} is missing"
  if ! grep -qxF "$START" "$DOC" || ! grep -qxF "$END" "$DOC"; then
    die "${DOC#"$ROOT"/} needs the lines $START and $END around the ports table"
  fi
  block="$(markdown)"
  tmp="$(mktemp)"
  trap 'rm -f "${tmp:-}"' EXIT
  awk -v start="$START" -v end="$END" -v block="$block" '
    $0 == start { print; print block; skip = 1; next }
    $0 == end { skip = 0 }
    !skip { print }
  ' "$DOC" >"$tmp"
  # Rewrite the file in place, so it keeps its mode (mktemp creates files with mode 0600).
  cat "$tmp" >"$DOC"
  log "updated the ports table in ${DOC#"$ROOT"/}"
}

ports_load || die "the port registry is malformed (see above)"
case "${1:-}" in
  '') table ;;
  --markdown) markdown ;;
  --update-docs) update_docs ;;
  *) die "usage: show-ports.sh [--markdown | --update-docs]" ;;
esac
