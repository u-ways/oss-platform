#!/usr/bin/env bash
# Check the repository's Markdown (design D9):
#   - every relative link outside openspec/ resolves (anchors stripped; http(s): and
#     mailto: links skipped)
#   - every `just <recipe>` in code spans or fenced blocks of README.md, AGENTS.md and
#     docs/*.md (not docs/adr/, which is historical) names a recipe of the root justfile
#   - every docs/adr/NNN-*.md but 000 is linked from docs/adr/README.md and has a header
#     table whose Status is Proposed, Accepted, Superseded or Deprecated
#   - CLAUDE.md is exactly "@AGENTS.md", and AGENTS.md has the headings
#     "## Where the truth lives" and "## Binding rules"
#   - a README Roadmap row whose first cell is a change id reads Done exactly when
#     openspec/changes/archive/*-<id> exists, and Planned otherwise
#   - docs/capstone.md IDs are unique, and every "Delivered by" entry is a change folder
#     (in flight or archived) or another repository written owner/repo
#
# Usage: scripts/check-docs.sh [root]   (default: the repository's top level)
# Output: one "<file>:<line>: <problem>" line per problem on stdout.
# Exit codes: 0 no problem; 1 problems found.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

root="$(cd "${1:-$ROOT}" && pwd -P)"
cd "$root"
problems=0
problem() {
  printf '%s\n' "$*"
  problems=$((problems + 1))
}

markdown_files() {
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git ls-files --cached --others --exclude-standard -- '*.md' ':!openspec/' | while IFS= read -r f; do
      if [[ -e "$f" ]]; then printf '%s\n' "$f"; fi
    done
  else
    find . -name '*.md' -not -path './openspec/*' -not -path './.git/*' | sed 's|^\./||'
  fi | LC_ALL=C sort -u
}

# scan <file>: print "L<TAB><line><TAB><link target>" for links outside code, and
# "J<TAB><line><TAB><recipe>" for `just <recipe>` inside code spans and fenced blocks
scan() {
  awk '
    function justs(text, n,   rest) {
      sub(/[ \t]#.*$/, "", text)
      rest = text
      while (match(rest, /(^|[^A-Za-z0-9_.\/-])just[ \t]+[a-z][a-z0-9-]*/)) {
        hit = substr(rest, RSTART, RLENGTH)
        sub(/^.*just[ \t]+/, "", hit)
        printf "J\t%d\t%s\n", n, hit
        rest = substr(rest, RSTART + RLENGTH)
      }
    }
    function links(text, n,   rest, t) {
      rest = text
      while (match(rest, /\]\([^)]*\)/)) {
        t = substr(rest, RSTART + 2, RLENGTH - 3)
        printf "L\t%d\t%s\n", n, t
        rest = substr(rest, RSTART + RLENGTH)
      }
      if (match(text, /^[ ]*\[[^]]+\]:[ \t]*[^ \t]+/)) {
        t = text
        sub(/^[ ]*\[[^]]+\]:[ \t]*/, "", t)
        sub(/[ \t].*$/, "", t)
        printf "L\t%d\t%s\n", n, t
      }
    }
    /^[ ]{0,3}(```|~~~)/ {
      fence = substr($0, match($0, /(```|~~~)/), 3)
      if (!infence) { infence = fence; next }
      if (fence == infence) { infence = ""; next }
    }
    infence { justs($0, NR); next }
    {
      count = split($0, parts, "`")
      for (i = 1; i <= count; i++) {
        if (i % 2 == 0 && i < count) justs(parts[i], NR)
        else links(parts[i], NR)
      }
    }
  ' "$1"
}

recipes=" "
if [[ -f justfile ]] && command -v just >/dev/null 2>&1; then
  recipes=" $(just --justfile justfile --summary 2>/dev/null || true) "
fi

while IFS= read -r file; do
  dir="$(dirname "$file")"
  check_recipes=0
  case "$file" in
    README.md | AGENTS.md) check_recipes=1 ;;
    docs/adr/*) ;;
    docs/*.md) check_recipes=1 ;;
  esac
  while IFS=$'\t' read -r kind line value; do
    if [[ "$kind" == L ]]; then
      target="${value#<}"
      target="${target%>}"
      target="${target%%[[:space:]]*}"
      case "$target" in
        '' | http://* | https://* | mailto:* | '#'*) continue ;;
      esac
      target="${target%%#*}"
      target="${target%%\?*}"
      if [[ "$target" == /* ]]; then
        path="${target#/}"
      else
        path="$dir/$target"
      fi
      [[ -e "$path" ]] || problem "$file:$line: broken link $value"
    elif [[ "$kind" == J ]] && ((check_recipes)) && [[ "$recipes" != " " ]]; then
      [[ "$recipes" == *" $value "* ]] || problem "$file:$line: just $value is not a recipe (just --summary)"
    fi
  done < <(scan "$file")
done < <(markdown_files)

# ADRs: indexed, with a valid status
if [[ -d docs/adr ]]; then
  for adr in docs/adr/[0-9][0-9][0-9]-*.md; do
    [[ -e "$adr" ]] || continue
    base="$(basename "$adr")"
    [[ "$base" != 000-* ]] || continue
    if [[ ! -f docs/adr/README.md ]] || ! grep -qE "\]\((\./)?${base//./\\.}\)" docs/adr/README.md; then
      problem "$adr:1: not listed in docs/adr/README.md"
    fi
    status="$(awk -F'|' '/^\| *Status *\|/ { want = NR + 2 } NR == want { gsub(/^ +| +$/, "", $2); print $2; exit }' "$adr")"
    case "$status" in
      Proposed | Accepted | Superseded | Deprecated) ;;
      *) problem "$adr:1: the header table's Status must be Proposed, Accepted, Superseded or Deprecated (found '${status}')" ;;
    esac
  done
fi

# Agent entry points
if [[ -e CLAUDE.md && "$(cat CLAUDE.md; printf x)" != $'@AGENTS.md\nx' ]]; then
  problem "CLAUDE.md:1: must contain exactly the line @AGENTS.md"
fi
if [[ -e CLAUDE.md || -e AGENTS.md ]]; then
  for heading in '## Where the truth lives' '## Binding rules'; do
    if [[ ! -f AGENTS.md ]] || ! grep -qxF "$heading" AGENTS.md; then
      problem "AGENTS.md:1: missing the heading '$heading'"
    fi
  done
fi

# README roadmap: Done exactly when the change is archived
if [[ -f README.md ]]; then
  while IFS=$'\t' read -r line id status; do
    archived=Planned
    for folder in openspec/changes/archive/*-"$id"; do
      if [[ -d "$folder" ]]; then archived=Done; fi
    done
    [[ "$status" == "$archived" ]] ||
      problem "README.md:$line: roadmap row $id reads '$status' but should read $archived"
  done < <(awk -F'|' '
    /^## / { inmap = ($0 ~ /^## Roadmap[[:space:]]*$/); col = 0; next }
    inmap && /^\|/ {
      if (!col) { for (i = 2; i < NF; i++) { h = $i; gsub(/^ +| +$/, "", h); if (h == "Status") col = i }; next }
      id = $2; gsub(/^ +| +$/, "", id)
      if (id !~ /^`[a-z0-9-]+`$/) next
      gsub(/`/, "", id); s = $col; gsub(/^ +| +$/, "", s)
      printf "%d\t%s\t%s\n", NR, id, s
    }' README.md)
fi

# Capstone coverage: unique IDs, delivering changes that exist
if [[ -f docs/capstone.md ]]; then
  declare -A seen=()
  while IFS=$'\t' read -r line id delivered; do
    if [[ -n "${seen[$id]:-}" ]]; then
      problem "docs/capstone.md:$line: duplicate ID $id (first on line ${seen[$id]})"
    else
      seen[$id]=$line
    fi
    IFS=',' read -ra entries <<<"$delivered"
    for entry in "${entries[@]}"; do
      entry="${entry//\`/}"
      entry="$(printf '%s' "$entry" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
      [[ -n "$entry" ]] || continue
      [[ ! "$entry" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || continue
      found=0
      [[ ! -d "openspec/changes/$entry" ]] || found=1
      for folder in openspec/changes/archive/*-"$entry"; do
        if [[ -d "$folder" ]]; then found=1; fi
      done
      ((found)) || problem "docs/capstone.md:$line: $id is delivered by $entry, which is not a change under openspec/changes/ or its archive"
    done
  done < <(awk -F'|' '
    /^\|/ {
      first = $2; gsub(/^ +| +$/, "", first)
      if (first == "ID") { col = 0; for (i = 2; i < NF; i++) { h = $i; gsub(/^ +| +$/, "", h); if (h == "Delivered by") col = i }; next }
      if (first ~ /^-+$/ || !col) next
      d = $col; gsub(/^ +| +$/, "", d)
      printf "%d\t%s\t%s\n", NR, first, d
    }
    !/^\|/ { col = 0 }' docs/capstone.md)
fi

((problems == 0))
