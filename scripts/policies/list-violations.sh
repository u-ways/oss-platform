#!/usr/bin/env bash
# List what Gatekeeper's audit found (design D9 of add-policy-guardrails): for every constraint
# its enforcement action, totalViolations and last audit time, then one line per reported
# violation, "<kind> <namespace>/<name>: <message>". The audit runs every 60 s and reports at
# most constraintViolationsLimit (20) violations per constraint; the total counts them all.
#
# Usage: scripts/policies/list-violations.sh
# Exit codes: 0 listed (whether or not there are violations); 1 the cluster cannot be read.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# == 0)) || die "usage: list-violations.sh"
require_cmd kubectl jq
require_cluster
json="$(kubectl get constraints -o json)" || die "cannot read the constraints; is Gatekeeper installed?"
if [[ "$(jq '.items | length' <<<"$json")" == 0 ]]; then
  log "no constraints on the cluster; run \`just apply-policies\`"
  exit 0
fi
jq -r '.items | sort_by(.metadata.name)[] | . as $c
  | (.status.totalViolations // 0) as $total | (.status.violations // []) as $listed
  | "\(.metadata.name) (\(.kind)): \(.spec.enforcementAction // "deny"), totalViolations \($total), last audit \(.status.auditTimestamp // "never")",
    ($listed[] | "  \(.kind) \(if (.namespace // "") == "" then "" else .namespace + "/" end)\(.name): \(.message)"),
    (if $total > ($listed | length) then "  … and \($total - ($listed | length)) more (constraintViolationsLimit)" else empty end)' <<<"$json"
