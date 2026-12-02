#!/usr/bin/env bash
# Remove the teams controller (add-team-tenancy): the Deployment first, so reconciliation stops,
# then its Service, monitor, network policy, code and configuration ConfigMaps, RBAC and admission
# policies. Every team stays, with the ClusterProjectType team-project and the agent quota role
# that its projects still render through, and the published snapshot. With `remove-teams` it then
# removes the managed teams (refused while any team namespace has Components): access bindings,
# ThunderID groups, namespaces, then the project type and the agent role.
#
# Usage: scripts/team-tenancy/uninstall-team-tenancy.sh [remove-teams]
# Exit codes: 0 done; 1 a step failed or a team still has Components (nothing removed then).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

remove_teams=""
case "${1:-}" in
  "") ;;
  remove-teams) remove_teams=1 ;;
  *) die "usage: uninstall-team-tenancy.sh [remove-teams]" ;;
esac
(($# <= 1)) || die "usage: uninstall-team-tenancy.sh [remove-teams]"
require_cmd kubectl python3
require_cluster

# managed_teams: the team-* namespaces that carry the managed-by label
managed_teams() {
  kubectl get namespaces -l app.kubernetes.io/managed-by=oss-platform-teams -o name | sed 's|^namespace/||' | grep '^team-' || true
}

if [[ -n "$remove_teams" ]]; then
  held=()
  while IFS= read -r ns; do
    [[ -n "$ns" ]] || continue
    count="$(kubectl -n "$ns" get components.openchoreo.dev -o name | wc -l)"
    ((count == 0)) || held+=("$ns ($count component(s))")
  done < <(managed_teams)
  ((${#held[@]} == 0)) || die "refusing remove-teams: these teams still have Components: ${held[*]}; move or delete them first"
fi

kubectl -n "$TT_NS" delete deployment teams-controller --ignore-not-found --wait=true >/dev/null
log "deleted deployment $TT_NS/teams-controller: reconciliation stopped"
kubectl -n "$TT_NS" delete service/teams-controller networkpolicy/teams-controller --ignore-not-found >/dev/null
kubectl -n "$TT_NS" delete servicemonitors.monitoring.coreos.com teams-controller --ignore-not-found >/dev/null 2>&1 || true
while IFS= read -r cm; do
  kubectl -n "$TT_NS" delete "$cm" --ignore-not-found >/dev/null
done < <(kubectl -n "$TT_NS" get configmaps -o name | grep -E '^configmap/teams-controller-(code|config)-' || true)
kubectl -n "$TT_NS" delete rolebinding/teams-controller role/teams-controller serviceaccount/teams-controller --ignore-not-found >/dev/null
kubectl delete clusterrolebinding/oss-platform-teams-controller clusterrole/oss-platform-teams-controller --ignore-not-found >/dev/null
kubectl delete validatingadmissionpolicybinding/oss-platform-teams-scope-guard validatingadmissionpolicy/oss-platform-teams-scope-guard \
  validatingadmissionpolicybinding/oss-platform-teams-project-type validatingadmissionpolicy/oss-platform-teams-project-type \
  --ignore-not-found >/dev/null
log "removed the controller's RBAC and admission policies"

if [[ -z "$remove_teams" ]]; then
  printf 'the teams controller is uninstalled; every team is kept (remove them with: just uninstall-team-tenancy remove-teams)\n'
  exit 0
fi

mapfile -t teams < <(managed_teams)
for ns in "${teams[@]}"; do
  [[ -n "$ns" ]] || continue
  kubectl delete clusterauthzrolebindings.openchoreo.dev "$ns" --ignore-not-found >/dev/null
done
tt_python "$ROOT/scripts/team-tenancy/idp_admin.py" delete-managed-groups
for ns in "${teams[@]}"; do
  [[ -n "$ns" ]] || continue
  kubectl delete namespace "$ns" --ignore-not-found --wait=false >/dev/null
  log "deleting namespace $ns"
done
for ns in "${teams[@]}"; do
  [[ -n "$ns" ]] || continue
  kubectl wait --for=delete "namespace/$ns" --timeout="${KUBE_WAIT_TIMEOUT}s" >/dev/null 2>&1 || true
done
kubectl delete clusterprojecttypes.openchoreo.dev team-project --ignore-not-found >/dev/null
kubectl delete clusterrolebinding/oss-platform:cluster-agent-quotas clusterrole/oss-platform:cluster-agent-quotas --ignore-not-found >/dev/null
printf 'removed %d team(s), the project type team-project and the agent quota role\n' "${#teams[@]}"
