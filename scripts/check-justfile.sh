#!/usr/bin/env bash
# Check the recipe conventions of a justfile and everything it imports (design D2):
#   - public recipes are named [verb]-[noun] in lower-case kebab case (the aggregates
#     default, check and verify excepted), have a description comment and at least one group
#   - every recipe with a server group, sync-server excepted, has [positional-arguments], the
#     one-line body  @scripts/on-server.sh {{ recipe_name() }} [--run <command> [args] --] "$@"
#     and an implementation that resolves to exactly one executable file
#   - no justfile declares a module (mod): recipes are imported, not namespaced
#
# Usage: scripts/check-justfile.sh [justfile]   (default: the root justfile)
#   With a justfile argument, the mod check covers it and the *.just files below its folder;
#   otherwise every tracked justfile and *.just file.
# Output: one line per problem on stdout.
# Exit codes: 0 no problem; 1 problems found or just could not read the justfile.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/delegate.sh"

AGGREGATES=" default check verify "
justfile="${1:-$ROOT/justfile}"
[[ -f "$justfile" ]] || die "justfile not found: $justfile"
dir="$(cd "$(dirname "$justfile")" && pwd -P)"
problems=0
errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT

problem() {
  printf '%s\n' "$*"
  problems=$((problems + 1))
}

# Modules: a textual check, so it works even when just cannot load the module.
if (($# > 0)); then
  mapfile -t files < <(
    printf '%s\n' "$justfile"
    find "$dir" -name '*.just' -type f | LC_ALL=C sort
  )
else
  mapfile -t files < <(cd "$ROOT" && git ls-files --cached --others --exclude-standard -- justfile '*.just' |
    while IFS= read -r f; do if [[ -e "$f" ]]; then printf '%s\n' "$ROOT/$f"; fi; done)
fi
for f in "${files[@]}"; do
  while IFS=: read -r line _; do
    problem "${f#"$ROOT"/}:$line: mod is not allowed: recipes are imported, not namespaced (use import \"just/<capability>.just\")"
  done < <(grep -nE '^[[:space:]]*mod\??[[:space:]]+[A-Za-z_]' "$f" || true)
done

if ! dump="$(just --justfile "$justfile" --dump --dump-format json 2>&1)"; then
  problem "cannot read $justfile: $dump"
  exit 1
fi

# One line per public recipe, fields separated by the unit separator (\x1f, so that empty
# fields survive read): name, description, groups (comma-separated),
# positional-arguments (yes/no), number of body lines, and the first body line rendered.
mapfile -t recipes < <(jq -r '
  def render: map(if type == "string" then .
    elif (.[0] == ["call", "recipe_name"]) then "{{ recipe_name() }}"
    else "{{ ? }}" end) | join("");
  .recipes | to_entries[] | select(.value.private | not) | .value as $r |
  [ .key,
    ($r.doc // ""),
    ([$r.attributes[] | objects | .group // empty] | join(",")),
    (if any($r.attributes[]; . == "positional-arguments") then "yes" else "no" end),
    ($r.body | length | tostring),
    (($r.body[0] // []) | render)
  ] | map(gsub("[\u001f\n]"; " ")) | join("\u001f")' <<<"$dump")

shape='^@scripts/on-server\.sh \{\{ recipe_name\(\) \}\}( .*)? "\$@"$'
for entry in "${recipes[@]}"; do
  IFS=$'\x1f' read -r name doc groups positional body_lines body <<<"$entry"
  if [[ "$AGGREGATES" != *" $name "* ]]; then
    [[ "$name" =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)+$ ]] ||
      problem "recipe $name: name must be [verb]-[noun] in lower-case kebab case"
    [[ -n "$groups" ]] || problem "recipe $name: no group; add [group('<name>')]"
  fi
  [[ -n "$doc" ]] || problem "recipe $name: no description; add a comment line above the recipe"

  [[ ",$groups," == *",server,"* && "$name" != sync-server ]] || continue
  [[ "$positional" == yes ]] || problem "server recipe $name: missing [positional-arguments]"
  if [[ "$body_lines" != 1 || ! "$body" =~ $shape ]]; then
    problem "server recipe $name: the body must be the single line @scripts/on-server.sh {{ recipe_name() }} [--run <command> [args] --] \"\$@\""
    continue
  fi
  middle="${BASH_REMATCH[1]}"
  read -ra words <<<"$middle"
  if ((${#words[@]} > 0)) && [[ "${words[0]}" != --run ]]; then
    problem "server recipe $name: unexpected words before \"\$@\": $middle"
  elif ! resolve_impl "$dir" "$name" "${words[@]}" 2>"$errors"; then
    problem "$(cat "$errors")"
  elif ((IMPL_ARGC != ${#words[@]})); then
    problem "server recipe $name: unexpected words after -- and before \"\$@\": $middle"
  fi
done

((problems == 0))
