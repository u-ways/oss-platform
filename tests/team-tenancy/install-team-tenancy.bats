#!/usr/bin/env bats
# Tests for scripts/team-tenancy/install-team-tenancy.sh against fake kubectl, kustomize and
# python3 (task 5.7): the namespace first, then the derived credentials, then the render with the
# controller image substituted, the ServiceMonitor only when its CRD exists, the rollout wait, and
# the pruning of generated ConfigMaps the Deployment no longer uses. No secret travels in an
# argument.
# covers: scripts/team-tenancy/install-team-tenancy.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_versions
  export FAKE_CRD=0
  fake python3 'if [[ "$*" == *portal.py ]]; then echo "kind: Group"; fi'
  fake kustomize 'printf "apiVersion: v1\nkind: ServiceAccount\nmetadata:\n  name: teams-controller\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: teams-controller\nspec:\n  template:\n    spec:\n      containers:\n        - name: controller\n          image: teams-controller\n"'
  tt_fake_kubectl '
case "$*" in
  "get crd servicemonitors.monitoring.coreos.com") exit "$FAKE_CRD" ;;
  *"get deployment teams-controller -o jsonpath"*) printf "teams-controller-code-new teams-controller-config-new " ;;
  *"get configmaps -o name"*) printf "configmap/teams-controller-code-old\nconfigmap/teams-controller-code-new\nconfigmap/teams-controller-config-new\nconfigmap/teams-source\n" ;;
esac
exit 0'
}

@test "a missing portal group file is seeded before the controller starts" {
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 0 ]
  seed="$(grep -nx 'kubectl -n openchoreo-control-plane create -f -' "$CALLS" | cut -d: -f1)"
  controller="$(grep -n '^kustomize build' "$CALLS" | cut -d: -f1)"
  [ "$seed" -lt "$controller" ]
  grep -Fq '"org.yaml": "kind: Group\n"' "$KUBECTL_STDIN_LOG"
}

@test "the namespace, the credentials, the render, the monitor, the rollout and the pruning run in order" {
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"the teams controller is ready"* ]]
  mapfile -t order < <(grep -nE 'namespace.yaml|credentials.py ensure|^kustomize build|apply --server-side --field-manager=oss-platform-team-tenancy --force-conflicts -f -|servicemonitor.yaml|rollout status|delete configmap' "$CALLS" | cut -d: -f1)
  [ "${#order[@]}" -eq 7 ]
  [ "$(printf '%s\n' "${order[@]}" | sort -n | tr '\n' ' ')" = "$(printf '%s\n' "${order[@]}" | tr '\n' ' ')" ]
  grep -q 'namespace.yaml' <(sed -n 1,5p "$CALLS")
  grep -q 'kubectl -n oss-platform-teams delete configmap teams-controller-code-old' "$CALLS"
  run ! grep -q 'delete configmap teams-controller-code-new' "$CALLS"
  run ! grep -q 'delete configmap teams-source' "$CALLS"
}

@test "the controller image is substituted from versions.env" {
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 0 ]
  grep -q "image: registry.example.test/python:3@sha256:" "$KUBECTL_STDIN_LOG"
  run ! grep -q "image: teams-controller$" "$KUBECTL_STDIN_LOG"
}

@test "without the ServiceMonitor CRD the monitor is skipped" {
  export FAKE_CRD=1
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"no ServiceMonitor CRD"* ]]
  run ! grep -q servicemonitor.yaml "$CALLS"
}

@test "a render without the image name stops before anything is applied" {
  fake kustomize 'printf "apiVersion: v1\nkind: ServiceAccount\nmetadata:\n  name: x\n"'
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"no teams-controller image to replace"* ]]
  run ! grep -q -- '--force-conflicts -f -' "$CALLS"
}

@test "no secret value or literal reaches an argument" {
  run scripts/team-tenancy/install-team-tenancy.sh
  [ "$status" -eq 0 ]
  run ! grep -qE 'from-literal|client-secret=|--token' "$CALLS"
  grep -q "python3 $REPO_ROOT/scripts/openchoreo/credentials.py ensure" "$CALLS"
}
