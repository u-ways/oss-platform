#!/usr/bin/env bash
# Print a ComponentRelease of a component as a cleaned snapshot for releases/ (design D8 of
# add-progressive-delivery): the object without its server-set fields, so applying it on a
# rebuilt cluster recreates the same immutable release. Read-only.
#
# Usage: scripts/progressive-delivery/export-release.sh <component> <release> [namespace]
#   namespace  the OpenChoreo namespace (default "default")
# Output: the snapshot (YAML) on stdout.
# Exit codes: 0 printed; 1 the release does not exist or belongs to another component; 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/releases.sh
source "$ROOT/scripts/progressive-delivery/releases.sh"

(($# >= 2 && $# <= 3)) || die 2 "usage: export-release.sh <component> <release> [namespace]"
component=$1 release=$2 ns=${3:-$PD_DEFAULT_NAMESPACE}
require_cmd kubectl yq
require_cluster
json="$(kubectl -n "$ns" get componentreleases.openchoreo.dev "$release" -o json 2>/dev/null)" ||
  die "ComponentRelease $ns/$release does not exist (just list-releases $component $ns)"
owner="$(yq -r '.spec.owner.componentName // ""' <<<"$json")"
[[ "$owner" == "$component" ]] ||
  die "ComponentRelease $ns/$release belongs to component '${owner:-none}', not $component"
clean_release <<<"$json"
