#!/usr/bin/env bash
# Remove the teams controller (add-team-tenancy): the Deployment first, so reconciliation stops,
# then its Service, monitor, network policy, code and configuration ConfigMaps, RBAC and its scope
# guard (the admission policy oss-platform-teams-scope-guard). Every team stays, with what still
# fences it: the ClusterProjectType team-project and the agent quota role that its projects render
# through, the admission policy oss-platform-teams-project-type that keeps new projects in team
# namespaces on team-project, and the published snapshot. With `remove-teams` it then removes the
# managed teams (refused while any team namespace has Components): access bindings, ThunderID
# groups, namespaces and, once every team namespace is gone, the project-type policy, the project
# type and the agent role.
#
# Usage: scripts/team-tenancy/uninstall-team-tenancy.sh [remove-teams]
# Exit codes: 0 done; 1 a step failed, a team still has Components (nothing removed then), or a
#   team namespace was still terminating after KUBE_WAIT_TIMEOUT (the type, the role and the
#   project-type policy are kept so a re-run can finish).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

remove_teams=""
case "${1:-}" in
  "") ;;
  remove-teams) remove_teams=1 ;;
  *) die "usage: uninstall-team-tenancy.sh [remove-teams]" ;;
esac
(($# <= 1)) || die "usage: uninstall-team-tenancy.sh [remove-teams]"
require_cmd kubectl jq python3
require_cluster

# Match the controller's two ownership marks, including a held team whose label drifted.
# A failed list must never be mistaken for an empty set of teams.
managed_teams() {
  kubectl get namespaces -o json | jq -er '
    [.items[].metadata | select(.name | startswith("team-"))
    | select(.labels["app.kubernetes.io/managed-by"] == "oss-platform-teams"
        or (.annotations | has("oss-platform.dev/team"))) | .name] | join("\n")'
}

if [[ -n "$remove_teams" ]]; then
  held=()
  namespaces="$(managed_teams)"
  mapfile -t teams < <(sed '/^$/d' <<<"$namespaces")
  for ns in "${teams[@]}"; do
    count="$(kubectl -n "$ns" get components.openchoreo.dev -o name | wc -l)"
    ((count == 0)) || held+=("$ns ($count component(s))")
  done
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
kubectl -n openchoreo-control-plane delete rolebinding/portal-team-groups role/portal-team-groups --ignore-not-found >/dev/null
kubectl delete clusterrolebinding/oss-platform-teams-controller clusterrole/oss-platform-teams-controller --ignore-not-found >/dev/null
kubectl delete validatingadmissionpolicybinding/oss-platform-teams-scope-guard validatingadmissionpolicy/oss-platform-teams-scope-guard \
  --ignore-not-found >/dev/null
log "removed the controller's RBAC and its scope guard"

if [[ -z "$remove_teams" ]]; then
  printf 'the teams controller is uninstalled; every team is kept, with the project type team-project and its admission policy (remove them with: just uninstall-team-tenancy remove-teams)\n'
  exit 0
fi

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
# The agent still needs its quota role, and team projects the type, to tear a terminating
# namespace's cells down: keep them (and the project-type policy) until every team namespace is gone.
remaining="$(managed_teams)"
mapfile -t left < <(sed '/^$/d' <<<"$remaining")
((${#left[@]} == 0)) ||
  die "these team namespaces are still terminating after ${KUBE_WAIT_TIMEOUT}s: ${left[*]}; kept the project type team-project, its admission policy and the agent quota role; see \`kubectl get namespace ${left[0]} -o yaml\` and re-run \`just uninstall-team-tenancy remove-teams\`"
kubectl delete validatingadmissionpolicybinding/oss-platform-teams-project-type validatingadmissionpolicy/oss-platform-teams-project-type \
  --ignore-not-found >/dev/null
kubectl delete clusterprojecttypes.openchoreo.dev team-project --ignore-not-found >/dev/null
kubectl delete clusterrolebinding/oss-platform:cluster-agent-quotas clusterrole/oss-platform:cluster-agent-quotas --ignore-not-found >/dev/null
oc_seed_portal_groups reset
printf 'removed %d team(s), the project-type policy, the project type team-project and the agent quota role\n' "${#teams[@]}"
