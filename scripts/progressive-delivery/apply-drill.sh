#!/usr/bin/env bash
# Apply the canary drill's project (design D12 of add-progressive-delivery): Project rollout-drill
# with its development and production ProjectReleaseBindings, the Component and its Workload (the
# probe image from versions.env). It waits until OpenChoreo has bound the latest release to
# development and the binding is Ready, and checks that both cell namespaces exist with their
# environment labels. Production is bound by `just apply-release rollout-drill` from
# releases/default/rollout-drill/ (or by the drill's first run). Running it again changes nothing.
#
# Usage: scripts/progressive-delivery/apply-drill.sh
# Environment: PD_DRILL_TIMEOUT (seconds for each wait, default 240)
# Exit codes: 0 applied and Ready; 1 an apply failed or a wait timed out (the message names it).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

DRILL="$PD_DIR/drill"
TIMEOUT="${PD_DRILL_TIMEOUT:-240}"
(($# == 0)) || die "usage: apply-drill.sh"
load_versions ROLLOUT_PROBE_IMAGE
require_cmd kubectl sed
require_cluster

apply() {
  kubectl apply --server-side --field-manager="$FIELD_MANAGER" -f "$@" >/dev/null
}

apply "$DRILL/project.yaml" || die "cannot apply the drill project"
apply "$DRILL/component.yaml" || die "cannot apply the drill component"
sed "s|@@ROLLOUT_PROBE_IMAGE@@|$ROLLOUT_PROBE_IMAGE|" "$DRILL/workload.yaml" | apply - ||
  die "cannot apply the drill workload"

deadline=$((SECONDS + TIMEOUT))
until [[ "$(kubectl -n default get releasebinding rollout-drill-development \
  -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" == True ]]; do
  ((SECONDS < deadline)) ||
    die "ReleaseBinding default/rollout-drill-development is not Ready after ${TIMEOUT}s (kubectl -n default describe releasebinding rollout-drill-development)"
  sleep "$KUBE_POLL_INTERVAL"
done
for env in development production; do
  until [[ -n "$(kubectl get namespaces -l "openchoreo.dev/project=rollout-drill,openchoreo.dev/environment=$env" -o name 2>/dev/null)" ]]; do
    ((SECONDS < deadline)) || die "no $env cell namespace for project rollout-drill after ${TIMEOUT}s"
    sleep "$KUBE_POLL_INTERVAL"
  done
  printf '%s namespace: %s\n' "$env" "$(kubectl get namespaces -l "openchoreo.dev/project=rollout-drill,openchoreo.dev/environment=$env" -o 'jsonpath={.items[0].metadata.name}')"
done
log "the drill project is applied and its development binding is Ready"
