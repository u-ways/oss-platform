#!/usr/bin/env bats
# Tests for scripts/team-tenancy/uninstall-team-tenancy.sh against a fake kubectl (task 5.8): the
# controller goes first and every team stays by default, still fenced by the project type and its
# admission policy; remove-teams is refused while a team has Components, otherwise removes access
# bindings, groups, namespaces, then the project-type policy, the project type and the agent role,
# and keeps those three when a team namespace is still terminating.
# covers: scripts/team-tenancy/uninstall-team-tenancy.sh

load ../helpers
load fixture

setup() {
  tt_setup
  export FAKE_COMPONENTS="" FAKE_STUCK=""
  fake python3
  tt_fake_kubectl '
case "$*" in
  "get namespaces -l app.kubernetes.io/managed-by=oss-platform-teams -o name") printf "namespace/team-payments\nnamespace/team-catalogue\n" ;;
  *"get components.openchoreo.dev -o name"*) if [[ "$*" == *team-payments* && -n "$FAKE_COMPONENTS" ]]; then echo component.openchoreo.dev/api; fi ;;
  *"get configmaps -o name"*) printf "configmap/teams-controller-code-a\nconfigmap/teams-source\n" ;;
  "get namespace team-payments -o name --ignore-not-found") if [[ -n "$FAKE_STUCK" ]]; then echo namespace/team-payments; fi ;;
esac
exit 0'
}

@test "without an argument the controller is removed first and every team stays" {
  run scripts/team-tenancy/uninstall-team-tenancy.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"every team is kept"* ]]
  first="$(grep -n 'delete' "$CALLS" | head -1)"
  [[ "$first" == *"delete deployment teams-controller"* ]]
  grep -q 'delete validatingadmissionpolicybinding/oss-platform-teams-scope-guard' "$CALLS"
  grep -q 'delete configmap/teams-controller-code-a' "$CALLS"
  run ! grep -qE 'delete (namespace|clusterauthzrolebindings|clusterprojecttypes)|teams-source|oss-platform-teams-project-type|cluster-agent-quotas' <(grep delete "$CALLS")
  run ! grep -q idp_admin "$CALLS"
}

@test "remove-teams removes access bindings, groups, namespaces, then the type and the agent role" {
  run scripts/team-tenancy/uninstall-team-tenancy.sh remove-teams
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed 2 team(s)"* ]]
  carb="$(grep -n 'delete clusterauthzrolebindings.openchoreo.dev team-payments' "$CALLS" | cut -d: -f1)"
  groups="$(grep -n 'idp_admin.py delete-managed-groups' "$CALLS" | cut -d: -f1)"
  ns="$(grep -n 'delete namespace team-payments' "$CALLS" | cut -d: -f1)"
  type="$(grep -n 'delete clusterprojecttypes.openchoreo.dev team-project' "$CALLS" | cut -d: -f1)"
  policy="$(grep -n 'delete validatingadmissionpolicybinding/oss-platform-teams-project-type' "$CALLS" | cut -d: -f1)"
  ((carb < groups && groups < ns && ns < policy && policy < type))
  grep -q 'delete clusterrolebinding/oss-platform:cluster-agent-quotas' "$CALLS"
}

@test "remove-teams keeps the type, its policy and the agent role while a team namespace is terminating" {
  export FAKE_STUCK=1
  run scripts/team-tenancy/uninstall-team-tenancy.sh remove-teams
  [ "$status" -eq 1 ]
  line="$(grep 'still terminating' <<<"$output")"
  [[ "$line" == *": team-payments;"* ]]
  grep -q 'delete namespace team-payments' "$CALLS"
  run ! grep -qE 'delete .*(clusterprojecttypes|oss-platform-teams-project-type|cluster-agent-quotas)' "$CALLS"
}

@test "remove-teams is refused while a team has Components, before anything is deleted" {
  export FAKE_COMPONENTS=1
  run scripts/team-tenancy/uninstall-team-tenancy.sh remove-teams
  [ "$status" -eq 1 ]
  [[ "$output" == *"team-payments (1 component(s))"* ]]
  run ! grep -q ' delete ' "$CALLS"
}

@test "an unknown argument is refused" {
  run scripts/team-tenancy/uninstall-team-tenancy.sh everything
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage:"* ]]
}
