#!/usr/bin/env bash
# Apply every production release record under releases/ (design D8 of add-progressive-delivery).
# A malformed record (validate_record in releases.sh) fails with a FAIL line and is not applied.
# A record whose owners are missing (a rebuilt cluster where the component is not registered yet)
# is skipped with a WARN line naming the missing object; the others are applied as
# `apply-release` applies them. A cluster that already matches the records does not change.
#
# Usage: scripts/progressive-delivery/apply-releases.sh
# Output: one "applied", "WARN … skipped" or "FAIL" line per record, then a summary.
# Exit codes: 0 every record was applied or skipped; 1 a record was malformed or an apply failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/releases.sh
source "$ROOT/scripts/progressive-delivery/releases.sh"

(($# == 0)) || die 2 "usage: apply-releases.sh"
require_cmd kubectl yq jq
require_cluster
applied=0 skipped=0 failed=0
while IFS= read -r file; do
  rel="${file#"$RELEASES_DIR"/}"
  ns="${rel%%/*}"
  component="${rel#*/}"
  component="${component%/production.yaml}"
  if ! invalid="$(validate_record "$component" "$ns")"; then
    printf 'FAIL %s/%s: refusing the record: %s\n' "$ns" "$component" "$invalid"
    failed=$((failed + 1))
    continue
  fi
  project="$(yq -r '.spec.owner.projectName // ""' "$file")"
  if [[ -z "$project" ]]; then
    printf 'FAIL %s/%s: production.yaml has no spec.owner.projectName\n' "$ns" "$component"
    failed=$((failed + 1))
    continue
  fi
  if ! absent="$(missing_owner "$component" "$ns" "$project")"; then
    printf 'WARN %s/%s skipped: %s\n' "$ns" "$component" "$absent"
    skipped=$((skipped + 1))
    continue
  fi
  if out="$(apply_record "$component" "$ns")"; then
    printf '%s\n' "$out"
    applied=$((applied + 1))
  else
    printf 'FAIL %s/%s: %s\n' "$ns" "$component" "$out"
    failed=$((failed + 1))
  fi
done < <(find "$RELEASES_DIR" -mindepth 3 -maxdepth 3 -name production.yaml 2>/dev/null | LC_ALL=C sort)
printf '%d applied, %d skipped, %d failed\n' "$applied" "$skipped" "$failed"
((failed == 0))
