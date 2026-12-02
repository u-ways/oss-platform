#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/release-canary.sh with a fake just: a new record, an
# update, an idempotent rewrite, an unknown release that leaves files untouched, a plain variable
# that looks like a credential, an apply failure that prints how to undo, and the refusal where
# the platform lives.

load ../helpers
load fixture

setup() {
  pd_setup
  export OSS_PD_ROOT="$BATS_TEST_TMPDIR/tree"
  RECORD="$OSS_PD_ROOT/releases/default/rollout-drill"
  export FAKE_RELEASE="$REPO_ROOT/tests/progressive-delivery/fixtures/component-release.json"
  # The fake just exports the fixture renamed to the requested release, as export-release would.
  fake just '
case "$1" in
  export-release)
    [[ "$3" != nope ]] || { echo "error: ComponentRelease default/nope does not exist" >&2; exit 1; }
    yq -P ".metadata.name = \"$3\" | del(.metadata.uid, .status)" "$FAKE_RELEASE" ;;
  apply-release) exit "${FAKE_APPLY_STATUS:-0}" ;;
esac'
  fake docker 'exit 0'
  CANARY="$REPO_ROOT/scripts/progressive-delivery/release-canary.sh"
}

@test "a first release writes the snapshot and a 4-replica binding, applies it and prints the git commands" {
  run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 0 ]
  [ "$(yq -r '.spec.releaseName' "$RECORD/production.yaml")" = rollout-drill-aaaa ]
  [ "$(yq -r '.spec.componentTypeEnvironmentConfigs.replicas' "$RECORD/production.yaml")" = 4 ]
  [ "$(yq -r '.metadata.name + " " + .spec.owner.projectName + " " + .spec.environment' "$RECORD/production.yaml")" = "rollout-drill-production rollout-drill production" ]
  [ "$(yq -r '.metadata.name' "$RECORD/rollout-drill-aaaa.yaml")" = rollout-drill-aaaa ]
  grep -q '^just export-release rollout-drill rollout-drill-aaaa default$' "$CALLS"
  grep -q '^just apply-release rollout-drill default$' "$CALLS"
  [[ "$output" == *"git add releases/default/rollout-drill/production.yaml releases/default/rollout-drill/rollout-drill-aaaa.yaml"* ]]
  [[ "$output" == *'git commit -m "chore(releases): release rollout-drill to production as rollout-drill-aaaa"'* ]]
}

@test "a later release changes only the release line and adds its snapshot" {
  run "$CANARY" rollout-drill rollout-drill-aaaa
  yq -i '.spec.componentTypeEnvironmentConfigs.replicas = 6' "$RECORD/production.yaml"
  run "$CANARY" rollout-drill rollout-drill-bbbb
  [ "$status" -eq 0 ]
  [ "$(yq -r '.spec.releaseName' "$RECORD/production.yaml")" = rollout-drill-bbbb ]
  [ "$(yq -r '.spec.componentTypeEnvironmentConfigs.replicas' "$RECORD/production.yaml")" = 6 ]
  [ -f "$RECORD/rollout-drill-aaaa.yaml" ] && [ -f "$RECORD/rollout-drill-bbbb.yaml" ]
}

@test "recording the same release again rewrites identical files" {
  run "$CANARY" rollout-drill rollout-drill-aaaa
  before="$(cat "$RECORD"/*.yaml | sha256sum)"
  run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 0 ]
  [ "$(cat "$RECORD"/*.yaml | sha256sum)" = "$before" ]
}

@test "an unknown release leaves every file under releases/ untouched" {
  run "$CANARY" rollout-drill rollout-drill-aaaa
  before="$(find "$OSS_PD_ROOT/releases" -type f -exec sha256sum {} + | sort)"
  run "$CANARY" rollout-drill nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"no file under releases/ was changed"* ]]
  [ "$(find "$OSS_PD_ROOT/releases" -type f -exec sha256sum {} + | sort)" = "$before" ]
  run ! grep -q 'apply-release.*nope' "$CALLS"
}

@test "a plain variable whose name looks like a credential is refused before any file is written" {
  jq '.spec.workload.container.env = [{"key":"APP_VERSION","value":"1"},{"key":"KEYCLOAK_URL","value":"u"},
    {"key":"DB_PASSWORD","value":"hunter2"},{"key":"API_KEY","value":"k"},{"key":"GITHUB_TOKEN","valueFrom":{"secretKeyRef":{"name":"t"}}}]' \
    "$FAKE_RELEASE" >"$BATS_TEST_TMPDIR/release.json"
  FAKE_RELEASE="$BATS_TEST_TMPDIR/release.json" run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 1 ]
  [[ "$output" == *"names look like credentials: DB_PASSWORD API_KEY."* ]]
  [[ "$output" == *"No file under releases/ was changed"* ]]
  [ ! -e "$OSS_PD_ROOT/releases" ]
  run ! grep -q '^just apply-release' "$CALLS"
  FAKE_RELEASE="$BATS_TEST_TMPDIR/release.json" RELEASE_CANARY_ALLOW_ENV="DB_PASSWORD API_KEY" run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 0 ]
  [ -f "$RECORD/rollout-drill-aaaa.yaml" ]
}

@test "a failed apply prints how to undo the files" {
  run "$CANARY" rollout-drill rollout-drill-aaaa
  FAKE_APPLY_STATUS=1 run "$CANARY" rollout-drill rollout-drill-bbbb
  [ "$status" -eq 1 ]
  [[ "$output" == *"git restore -- releases/default/rollout-drill/production.yaml"* ]]
  [[ "$output" == *"rm releases/default/rollout-drill/rollout-drill-bbbb.yaml"* ]]
}

@test "it refuses to run where the platform lives and changes no file" {
  OSS_PLATFORM_SERVER=local run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 1 ]
  [[ "$output" == *"runs on the workstation"* ]]
  fake docker 'echo 0123456789ab'
  run "$CANARY" rollout-drill rollout-drill-aaaa
  [ "$status" -eq 1 ]
  [[ "$output" == *"an oss-platform cluster runs on this machine"* ]]
  [ ! -e "$OSS_PD_ROOT/releases" ]
  run ! grep -q '^just ' "$CALLS"
}

@test "names that are not DNS labels are refused" {
  run "$CANARY" "Bad_Name" r
  [ "$status" -eq 2 ]
}
