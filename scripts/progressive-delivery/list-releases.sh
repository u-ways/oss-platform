#!/usr/bin/env bash
# List a component's ComponentReleases (design D8 of add-progressive-delivery): name, image, age
# and the environments each one is bound to, newest first. Read-only.
#
# Usage: scripts/progressive-delivery/list-releases.sh <component> [namespace]
# Exit codes: 0 listed (an empty list says so); 1 the cluster cannot be read; 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

(($# >= 1 && $# <= 2)) || die 2 "usage: list-releases.sh <component> [namespace]"
component=$1 ns=${2:-$PD_DEFAULT_NAMESPACE}
require_cmd kubectl jq column
require_cluster
releases="$(kubectl -n "$ns" get componentreleases.openchoreo.dev -o json)" || die "cannot list ComponentReleases in $ns"
bindings="$(kubectl -n "$ns" get releasebindings.openchoreo.dev -o json)" || die "cannot list ReleaseBindings in $ns"
now="$(date -u +%s)"
{
  printf 'RELEASE\tIMAGE\tAGE\tBOUND TO\n'
  jq -r --arg c "$component" --argjson now "$now" --argjson b "$bindings" '
    def age: ($now - (. | fromdateiso8601)) as $s
      | if $s < 3600 then "\($s / 60 | floor)m" elif $s < 172800 then "\($s / 3600 | floor)h" else "\($s / 86400 | floor)d" end;
    [.items[] | select(.spec.owner.componentName == $c)] | sort_by(.metadata.creationTimestamp) | reverse | .[]
    | .metadata.name as $n
    | [$n, (.spec.workload.container.image // "-"), (.metadata.creationTimestamp | age),
       ([$b.items[] | select(.spec.owner.componentName == $c and .spec.releaseName == $n) | .spec.environment] | sort | join(",") | if . == "" then "-" else . end)]
    | @tsv' <<<"$releases"
} | column -t -s $'\t'
