#!/usr/bin/env bash
# Install or converge the team layer (add-team-tenancy): the namespace first, then the derived
# IdP Secret through the platform credentials (credentials.py ensure, add-openchoreo-core's
# contract), then the kustomize render of platform/team-tenancy with the controller image
# substituted from TEAMS_CONTROLLER_IMAGE, applied server-side (the agent quota role comes before
# the project type in the render), the ServiceMonitor when its CRD exists, a wait for the rollout,
# and the removal of controller code and configuration ConfigMaps the Deployment no longer uses.
# No secret value appears in any argument: credentials.py writes Secrets through stdin.
#
# Usage: scripts/team-tenancy/install-team-tenancy.sh
# Exit codes: 0 the controller is Ready; 1 a step failed (named on stderr).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 0)) || die "usage: install-team-tenancy.sh"
require_cmd kubectl kustomize yq jq python3
load_versions TEAMS_CONTROLLER_IMAGE
require_cluster
dir="$ROOT/platform/team-tenancy"

log "==> namespace $TT_NS"
kubectl apply --server-side --field-manager=oss-platform-team-tenancy -f "$dir/namespace.yaml" >/dev/null

log "==> derived credentials (teams-controller-idp)"
python3 "$ROOT/scripts/openchoreo/credentials.py" ensure >/dev/null

log "==> controller, RBAC, admission policies, project type"
oc_seed_portal_groups
render="$(kustomize build "$dir")" || die "kustomize build $dir failed"
render="$(printf '%s\n' "$render" |
  yq '(select(.kind == "Deployment") | .spec.template.spec.containers[] | select(.image == "teams-controller") | .image) = strenv(TEAMS_CONTROLLER_IMAGE)')"
[[ "$render" == *"image: $TEAMS_CONTROLLER_IMAGE"* ]] || die "the render has no teams-controller image to replace"
printf '%s\n' "$render" | kubectl apply --server-side --field-manager=oss-platform-team-tenancy --force-conflicts -f - >/dev/null

if kubectl get crd servicemonitors.monitoring.coreos.com >/dev/null 2>&1; then
  kubectl apply --server-side --field-manager=oss-platform-team-tenancy -f "$dir/monitoring/servicemonitor.yaml" >/dev/null
  log "applied the ServiceMonitor"
else
  log "no ServiceMonitor CRD: the controller's metrics are not scraped"
fi

log "==> rollout"
kubectl -n "$TT_NS" rollout status deployment/teams-controller --timeout="${KUBE_WAIT_TIMEOUT}s" >/dev/null ||
  die "deployment $TT_NS/teams-controller did not become ready within ${KUBE_WAIT_TIMEOUT}s"

# The generated ConfigMaps the Deployment references now; older ones are pruned.
used="$(kubectl -n "$TT_NS" get deployment teams-controller \
  -o jsonpath='{range .spec.template.spec.volumes[*]}{.configMap.name}{" "}{range .projected.sources[*]}{.configMap.name}{" "}{end}{end}')"
while IFS= read -r cm; do
  name="${cm#configmap/}"
  [[ " $used " == *" $name "* ]] && continue
  kubectl -n "$TT_NS" delete configmap "$name" --ignore-not-found >/dev/null
  log "pruned configmap $name"
done < <(kubectl -n "$TT_NS" get configmaps -o name | grep -E '^configmap/teams-controller-(code|config)-' || true)
printf 'the teams controller is ready (%s)\n' "$TEAMS_CONTROLLER_IMAGE"
