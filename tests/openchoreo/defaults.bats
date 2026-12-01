#!/usr/bin/env bats
# The workflow patch fits every vendored ClusterComponentType, and every Project has a binding
# per environment it deploys to (spec: No workflow plane; Default projects and component types).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
  DEFAULTS="$ROOT_COPY/platform/openchoreo/defaults"
}

@test "the defaults pass as committed" {
  run_checks defaults
  [ "$status" -eq 0 ]
}

@test "the patch must target every ClusterComponentType" {
  yq -i '.patches[0].target.kind = "ClusterTrait"' "$DEFAULTS/kustomization.yaml"
  run_checks defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"the allowedWorkflows patch does not target every ClusterComponentType"* ]]
}

@test "a vendored file left out of the kustomization fails" {
  yq -i 'del(.resources[] | select(. == "upstream/component-types/worker.yaml"))' "$DEFAULTS/kustomization.yaml"
  run_checks defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"kustomization.yaml does not list upstream/component-types/worker.yaml"* ]]
}

@test "Project default without a production binding fails" {
  yq -i 'del(select(.kind == "ProjectReleaseBinding" and .metadata.name == "default-production"))' "$DEFAULTS/projects.yaml"
  run_checks defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"Project default has no ProjectReleaseBinding for production"* ]]
}

@test "a Project without any binding fails" {
  yq -i 'del(select(.kind == "ProjectReleaseBinding" and .metadata.name == "smoke-development"))' "$DEFAULTS/projects.yaml"
  run_checks defaults
  [ "$status" -ne 0 ]
  [[ "$output" == *"Project smoke has no ProjectReleaseBinding"* ]]
}
