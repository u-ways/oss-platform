#!/usr/bin/env bash
# Re-export every page of every docs/*.drawio to docs/<base>-<slug>.png, where <slug> is the
# page name in lower-case kebab form ("1 Golden path" becomes 1-golden-path). Page names come
# from the file's <diagram name="…"> elements, because draw.io silently renders the last page
# for a page index past the end. Exports are at scale 2 with a 10 px border and the diagram
# embedded, so an unchanged diagram re-exports to identical files.
#
# Usage: scripts/export-diagrams.sh
# Environment: DISPLAY or WAYLAND_DISPLAY; without either, xvfb-run provides a display
# Requires: draw.io Desktop's drawio command (a workstation tool, not pinned)
# Output: the path of each exported PNG on stdout.
# Exit codes: 0 exported; 1 drawio or a display is missing, a file has no named page, or an
#   export failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

command -v drawio >/dev/null 2>&1 ||
  die "drawio not found: install draw.io Desktop (https://github.com/jgraph/drawio-desktop/releases)"
runner=()
if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
  command -v xvfb-run >/dev/null 2>&1 ||
    die "no display (DISPLAY or WAYLAND_DISPLAY) and no xvfb-run: run this in a desktop session or install xvfb"
  runner=(xvfb-run -a)
fi

shopt -s nullglob
files=("$ROOT"/docs/*.drawio)
((${#files[@]} > 0)) || die "no docs/*.drawio file to export"
for file in "${files[@]}"; do
  base="$(basename "$file" .drawio)"
  mapfile -t pages < <(grep -o '<diagram [^>]*name="[^"]*"' "$file" | sed 's/.*name="\([^"]*\)"$/\1/')
  ((${#pages[@]} > 0)) || die "${file#"$ROOT"/} has no <diagram name=\"…\"> page"
  for i in "${!pages[@]}"; do
    name="${pages[$i]//&amp;/\&}"
    slug="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    out="$ROOT/docs/$base-$slug.png"
    "${runner[@]}" drawio --export --format png --page-index "$((i + 1))" --scale 2 --border 10 \
      --embed-diagram --output "$out" "$file" >/dev/null
    [[ -s "$out" ]] || die "drawio did not write ${out#"$ROOT"/}"
    printf '%s\n' "${out#"$ROOT"/}"
  done
done
