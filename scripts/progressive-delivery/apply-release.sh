#!/usr/bin/env bash
# Apply one component's production release record from releases/<namespace>/<component>/ (design
# D8 of add-progressive-delivery): first check the record itself (validate_record in releases.sh:
# one document per file, the expected kinds, names, namespace, environment and owner) and its
# owners (the Component, its Project, the Project's production ProjectReleaseBinding and cell
# namespace), and fail naming the first problem, before anything is applied; then apply the snapshot the record names and the
# production ReleaseBinding, server-side with the field manager oss-platform. Re-applying the
# record removes any field the same manager added since, such as the drill's overrides.
#
# Usage: scripts/progressive-delivery/apply-release.sh <component> [namespace]
# Exit codes: 0 applied; 1 the record is missing or malformed, an owner is missing, or an apply
#   failed; 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/releases.sh
source "$ROOT/scripts/progressive-delivery/releases.sh"

(($# >= 1 && $# <= 2)) || die 2 "usage: apply-release.sh <component> [namespace]"
component=$1 ns=${2:-$PD_DEFAULT_NAMESPACE}
require_cmd kubectl yq jq
dir="$(record_dir "$component" "$ns")"
[[ -f "$dir/production.yaml" ]] || die "no release record for $ns/$component (${dir#"$PD_ROOT"/}/production.yaml)"
invalid="$(validate_record "$component" "$ns")" || die "refusing the release record of $ns/$component: $invalid; nothing was applied"
project="$(yq -r '.spec.owner.projectName // ""' "$dir/production.yaml")"
[[ -n "$project" ]] || die "${dir#"$PD_ROOT"/}/production.yaml has no spec.owner.projectName"
require_cluster
if ! absent="$(missing_owner "$component" "$ns" "$project")"; then
  die "cannot apply the release of $ns/$component: $absent; nothing was applied"
fi
out="$(apply_record "$component" "$ns")" || die "$out"
printf '%s\n' "$out"
