#!/usr/bin/env bats
# The drill's manifests and its apply and delete recipes (task 9.1 of add-progressive-delivery):
# the image token, the Project's type and both ProjectReleaseBindings, and the recipes' calls
# against a fake cluster.
# covers: scripts/progressive-delivery/apply-drill.sh
# covers: scripts/progressive-delivery/delete-drill.sh

load ../helpers
load fixture

setup() {
  pd_setup
  DRILL="$REPO_ROOT/platform/progressive-delivery/drill"
  S="$REPO_ROOT/scripts/progressive-delivery"
}

@test "the workload carries the image token and the probe's endpoint and env" {
  [ "$(yq -r '.spec.container.image' "$DRILL/workload.yaml")" = "@@ROLLOUT_PROBE_IMAGE@@" ]
  [ "$(yq -r '.spec.endpoints.http.type + " " + (.spec.endpoints.http.port | tostring)' "$DRILL/workload.yaml")" = "HTTP 8080" ]
  [ "$(yq -r '[.spec.container.env[] | .key + "=" + .value] | join(" ")' "$DRILL/workload.yaml")" = "APP_VERSION=1.0.0 FAULT_EVERY=0" ]
}

@test "the project has a type and one binding per environment it deploys to" {
  [ "$(yq -r 'select(.kind == "Project") | .spec.type.kind + "/" + .spec.type.name' "$DRILL/project.yaml")" = ClusterProjectType/default ]
  [ "$(yq -r 'select(.kind == "ProjectReleaseBinding") | .metadata.name + ":" + .spec.environment + ":" + .metadata.labels."openchoreo.dev/environment"' "$DRILL/project.yaml" | grep -v '^---$' | paste -sd' ')" = \
    "rollout-drill-development:development:development rollout-drill-production:production:production" ]
  [ "$(yq -r '[.metadata.labels // {} | keys[] | select(. == "oss-platform.dev/verify")] | length' "$DRILL/project.yaml" | sort -u)" = 0 ]
}

@test "the component uses the golden-path type as the probe's user" {
  [ "$(yq -r '.spec.componentType.name' "$DRILL/component.yaml")" = deployment/rollout-service ]
  [ "$(yq -r '.spec.parameters.runAsUser' "$DRILL/component.yaml")" = 65532 ]
  [ "$(yq -r '.spec.autoDeploy' "$DRILL/component.yaml")" = true ]
}

@test "apply-drill applies the manifests with the pinned image, waits for development and checks its render" {
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get releasebinding rollout-drill-development"*) echo True ;;
  *"get namespaces"*"-o name"*) echo namespace/dp-x ;;
  *"get namespaces"*) echo dp-default-rollout-drill-x-1a2b3c4d ;;
  *"get deployments -l openchoreo.dev/component=rollout-drill"*) echo "${FAKE_DEV_REPLICAS:-1}" ;;
  *"get rollouts.argoproj.io -l openchoreo.dev/component=rollout-drill"*) echo "${FAKE_DEV_ROLLOUT:-}" ;;
esac'
  run "$S/apply-drill.sh"
  [ "$status" -eq 0 ]
  image="$(sed -n 's/^ROLLOUT_PROBE_IMAGE=//p' "$REPO_ROOT/versions.env")"
  grep -q "image: \"$image\"" "$KUBECTL_STDIN_LOG"
  [ "$(grep -c 'apply --server-side --field-manager=oss-platform' "$CALLS")" -eq 3 ]
  [[ "$output" == *"development namespace: "* && "$output" == *"production namespace: "* ]]
  [[ "$output" == *"development render: one Deployment with 1 replica, no Rollout"* ]]
  grep -q 'kubectl -n dp-default-rollout-drill-x-1a2b3c4d get rollouts.argoproj.io -l openchoreo.dev/component=rollout-drill -o name' "$CALLS"
  # A Rollout in development, or a Deployment that is not at 1 replica, fails the recipe.
  FAKE_DEV_ROLLOUT=rollout.argoproj.io/x run "$S/apply-drill.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"development renders a Rollout (rollout.argoproj.io/x)"* ]]
  FAKE_DEV_REPLICAS=0 PD_DRILL_TIMEOUT=0 run "$S/apply-drill.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the development render has no single Deployment with 1 replica"* ]]
}

@test "apply-drill names a binding that does not become Ready" {
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get releasebinding"*) echo False ;;
esac'
  PD_DRILL_TIMEOUT=0 run "$S/apply-drill.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ReleaseBinding default/rollout-drill-development is not Ready"* ]]
}

@test "delete-drill deletes the bindings, workload, component and project" {
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get releasebindings -o json"*) echo "{\"items\":[{\"metadata\":{\"name\":\"rollout-drill-production\"},\"spec\":{\"owner\":{\"componentName\":\"rollout-drill\",\"projectName\":\"rollout-drill\"}}},{\"metadata\":{\"name\":\"other\"},\"spec\":{\"owner\":{\"componentName\":\"x\",\"projectName\":\"y\"}}}]}" ;;
esac'
  run "$S/delete-drill.sh"
  [ "$status" -eq 0 ]
  grep -q 'delete releasebinding rollout-drill-production' "$CALLS"
  run ! grep -q 'delete releasebinding other' "$CALLS"
  grep -q 'delete workload rollout-drill' "$CALLS"
  grep -q 'delete component rollout-drill' "$CALLS"
  grep -q 'delete projectreleasebinding rollout-drill-development rollout-drill-production' "$CALLS"
  grep -q 'delete project rollout-drill' "$CALLS"
}
