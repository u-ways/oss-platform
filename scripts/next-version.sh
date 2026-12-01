#!/usr/bin/env bash
# Print the next release version (design D13). The major comes from .project-version at the
# git top level; with no v<major>.<minor>.<patch> tag the next version is v0.1.0 for major 0
# and v<major>.0.0 otherwise; else the minor of the highest such tag goes up by one and the
# patch resets to 0. Tags that are not vX.Y.Z are ignored.
#
# Usage: scripts/next-version.sh   (run inside the repository)
# Output: the version on stdout, for example v0.4.0.
# Exit codes: 0 printed; 1 .project-version is not an integer, or a tag has a higher major.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

top="$(git rev-parse --show-toplevel)"
[[ -f "$top/.project-version" ]] || die "$top/.project-version not found"
major="$(tr -d '[:space:]' <"$top/.project-version")"
[[ "$major" =~ ^[0-9]+$ ]] || die ".project-version must hold one integer (found '$major')"
major=$((10#$major))

mapfile -t tags < <(git -C "$top" tag -l 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V || true)
highest=""
for tag in "${tags[@]}"; do
  IFS=. read -r tag_major minor _ <<<"${tag#v}"
  if ((10#$tag_major > major)); then
    die "tag $tag has a higher major than .project-version ($major); raise .project-version first"
  fi
  if ((10#$tag_major == major)); then
    highest=$((10#$minor))
  fi
done

if [[ -n "$highest" ]]; then
  printf 'v%d.%d.0\n' "$major" "$((highest + 1))"
elif ((major == 0)); then
  printf 'v0.1.0\n'
else
  printf 'v%d.0.0\n' "$major"
fi
