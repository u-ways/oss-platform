#!/usr/bin/env bats
# Tests for the release recipes of add-progressive-delivery (design D8) with a fake cluster:
# export-release (cleaning, missing release), apply-release (record validation and owner checks
# before any apply, the snapshot before the binding) and apply-releases (WARN and skip, malformed
# records, apply errors).
# covers: scripts/progressive-delivery/releases.sh
# covers: scripts/progressive-delivery/export-release.sh
# covers: scripts/progressive-delivery/apply-release.sh
# covers: scripts/progressive-delivery/apply-releases.sh
# covers: scripts/progressive-delivery/list-releases.sh

load ../helpers
load fixture

setup() {
  pd_setup
  export OSS_PD_ROOT="$BATS_TEST_TMPDIR/tree"
  RECORD="$OSS_PD_ROOT/releases/default/rollout-drill"
  mkdir -p "$RECORD"
  export FAKE_RELEASE="$REPO_ROOT/tests/progressive-delivery/fixtures/component-release.json"
  fake kubectl "source '$REPO_ROOT/tests/progressive-delivery/fixtures/fake-kubectl.bash'"
  S="$REPO_ROOT/scripts/progressive-delivery"
}

record() {
  local dir=${1:-$RECORD} project=${2:-rollout-drill}
  mkdir -p "$dir"
  cat >"$dir/production.yaml" <<YAML
apiVersion: openchoreo.dev/v1alpha1
kind: ReleaseBinding
metadata:
  name: $(basename "$dir")-production
  namespace: $(basename "$(dirname "$dir")")
spec:
  owner:
    projectName: $project
    componentName: $(basename "$dir")
  environment: production
  releaseName: rel-1
YAML
  snapshot "$dir" rel-1
}

# snapshot <dir> <release> [component]: a minimal ComponentRelease snapshot beside a record
snapshot() {
  local dir=$1 release=$2 component=${3:-$(basename "$1")}
  cat >"$dir/$release.yaml" <<YAML
apiVersion: openchoreo.dev/v1alpha1
kind: ComponentRelease
metadata:
  name: $release
  namespace: $(basename "$(dirname "$dir")")
spec:
  owner:
    projectName: rollout-drill
    componentName: $component
YAML
}

@test "export-release prints a cleaned snapshot" {
  run --separate-stderr "$S/export-release.sh" rollout-drill rollout-drill-6475cf4bb6
  [ "$status" -eq 0 ]
  json="$(yq -o=json <<<"$output")"
  [ "$(jq -r '.metadata | keys | join(",")' <<<"$json")" = name,namespace ]
  jq -e '.status == null and .spec.owner.componentName == "rollout-drill" and .spec.workload.container.image != null' <<<"$json"
}

@test "export-release fails for a missing release, or one of another component" {
  FAKE_NO_RELEASE=1 run "$S/export-release.sh" rollout-drill nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"ComponentRelease default/nope does not exist"* ]]
  run "$S/export-release.sh" other rollout-drill-6475cf4bb6
  [ "$status" -eq 1 ]
  [[ "$output" == *"belongs to component 'rollout-drill', not other"* ]]
}

@test "apply-release applies the snapshot, then the binding, server-side as oss-platform" {
  record
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 0 ]
  [[ "$output" == *"applied default/rollout-drill: release rel-1"* ]]
  applies="$(grep ' apply ' "$CALLS")"
  [ "$(sed -n 1p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $RECORD/rel-1.yaml" ]
  [ "$(sed -n 2p <<<"$applies")" = "kubectl apply --server-side --field-manager=oss-platform -f $RECORD/production.yaml" ]
}

@test "apply-release for a record whose Component is missing names it and applies nothing" {
  record
  FAKE_MISSING=component run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"Component default/rollout-drill does not exist; nothing was applied"* ]]
  run ! grep -q ' apply ' "$CALLS"
}

@test "apply-release names each missing owner" {
  record
  for owner in project prb cell; do
    FAKE_MISSING=$owner run "$S/apply-release.sh" rollout-drill
    [ "$status" -eq 1 ]
  done
  FAKE_MISSING=project run "$S/apply-release.sh" rollout-drill
  [[ "$output" == *"Project default/rollout-drill does not exist"* ]]
  FAKE_MISSING=prb run "$S/apply-release.sh" rollout-drill
  [[ "$output" == *"has no production ProjectReleaseBinding"* ]]
  FAKE_MISSING=cell run "$S/apply-release.sh" rollout-drill
  [[ "$output" == *"has no production cell namespace yet"* ]]
}

@test "apply-release fails without a record or its snapshot" {
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"no release record for default/rollout-drill"* ]]
  record
  rm "$RECORD/rel-1.yaml"
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"no snapshot"*"rel-1.yaml"* ]]
}

@test "apply-release refuses a record that carries a second document, and applies nothing" {
  record
  printf -- '---\napiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRoleBinding\nmetadata:\n  name: x\n' >>"$RECORD/production.yaml"
  [ "$(yq -r '.spec.releaseName' "$RECORD/production.yaml" | head -1)" = rel-1 ]
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing the release record of default/rollout-drill: releases/default/rollout-drill/production.yaml must hold exactly one YAML document; nothing was applied"* ]]
  run ! grep -q ' apply ' "$CALLS"
}

@test "apply-release refuses a releaseName that is not a DNS label" {
  record
  mkdir -p "$OSS_PD_ROOT/platform/x"
  printf 'kind: ClusterRoleBinding\n' >"$OSS_PD_ROOT/platform/x/y.yaml"
  yq -i '.spec.releaseName = "../../../platform/x/y"' "$RECORD/production.yaml"
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"spec.releaseName '../../../platform/x/y' is not a DNS label"* ]]
  run ! grep -q ' apply ' "$CALLS"
}

@test "apply-release refuses a binding or snapshot of another component, namespace or environment" {
  record
  yq -i '.spec.environment = "development"' "$RECORD/production.yaml"
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"production.yaml must be ReleaseBinding rollout-drill-production in namespace default for environment production owned by component rollout-drill"* ]]
  record
  snapshot "$RECORD" rel-1 other
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"rel-1.yaml must be ComponentRelease rel-1 in namespace default owned by component rollout-drill"* ]]
  record
  yq -i '.kind = "ConfigMap"' "$RECORD/rel-1.yaml"
  run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  run ! grep -q ' apply ' "$CALLS"
}

@test "apply-releases fails a malformed record and still applies the others" {
  record
  record "$OSS_PD_ROOT/releases/team-a/api"
  yq -i '.metadata.namespace = "team-b"' "$OSS_PD_ROOT/releases/team-a/api/production.yaml"
  run "$S/apply-releases.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"applied default/rollout-drill: release rel-1"* ]]
  [[ "$output" == *"FAIL team-a/api: refusing the record: releases/team-a/api/production.yaml must be ReleaseBinding api-production in namespace team-a"* ]]
  [[ "$output" == *"1 applied, 0 skipped, 1 failed"* ]]
  run ! grep -q " apply .*releases/team-a/api" "$CALLS"
}

@test "an apply error fails apply-release" {
  record
  FAKE_APPLY_FAIL=production.yaml run "$S/apply-release.sh" rollout-drill
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot apply the production ReleaseBinding of default/rollout-drill"* ]]
}

@test "apply-releases applies every registered record" {
  record
  record "$OSS_PD_ROOT/releases/team-a/api"
  run "$S/apply-releases.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"applied default/rollout-drill: release rel-1"* ]]
  [[ "$output" == *"applied team-a/api: release rel-1"* ]]
  [[ "$output" == *"2 applied, 0 skipped, 0 failed"* ]]
}

@test "apply-releases skips a component whose project binding is missing with a WARN, and exits zero" {
  record
  FAKE_MISSING=prb run "$S/apply-releases.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN default/rollout-drill skipped: Project default/rollout-drill has no production ProjectReleaseBinding"* ]]
  [[ "$output" == *"0 applied, 1 skipped, 0 failed"* ]]
  run ! grep -q ' apply ' "$CALLS"
}

@test "apply-releases skips an unregistered Component with a WARN" {
  record
  FAKE_MISSING=component run "$S/apply-releases.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN default/rollout-drill skipped: Component default/rollout-drill does not exist"* ]]
}

@test "apply-releases exits non-zero on an apply error" {
  record
  FAKE_APPLY_FAIL=rel-1.yaml run "$S/apply-releases.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL default/rollout-drill: cannot apply ComponentRelease default/rel-1"* ]]
  [[ "$output" == *"0 applied, 0 skipped, 1 failed"* ]]
}

@test "list-releases shows release, image, age and bound environments" {
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *componentreleases*) echo "{\"items\":[{\"metadata\":{\"name\":\"r-1\",\"creationTimestamp\":\"2026-01-01T00:00:00Z\"},\"spec\":{\"owner\":{\"componentName\":\"c\"},\"workload\":{\"container\":{\"image\":\"img:1\"}}}},{\"metadata\":{\"name\":\"r-2\",\"creationTimestamp\":\"2026-01-02T00:00:00Z\"},\"spec\":{\"owner\":{\"componentName\":\"c\"},\"workload\":{\"container\":{\"image\":\"img:2\"}}}},{\"metadata\":{\"name\":\"x-1\",\"creationTimestamp\":\"2026-01-02T00:00:00Z\"},\"spec\":{\"owner\":{\"componentName\":\"x\"}}}]}" ;;
  *releasebindings*) echo "{\"items\":[{\"spec\":{\"owner\":{\"componentName\":\"c\"},\"releaseName\":\"r-1\",\"environment\":\"production\"}},{\"spec\":{\"owner\":{\"componentName\":\"c\"},\"releaseName\":\"r-2\",\"environment\":\"development\"}}]}" ;;
esac'
  run "$S/list-releases.sh" c
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == RELEASE*IMAGE*AGE*"BOUND TO" ]]
  [[ "${lines[1]}" == r-2*img:2*development ]]
  [[ "${lines[2]}" == r-1*img:1*production ]]
  [ "${#lines[@]}" -eq 3 ]
}
