#!/usr/bin/env bats
# Tests for scripts/observability/update-rollouts-dashboard.sh against a fake curl: it vendors the
# file at a release tag and prints its sha256, and refuses anything that is not a tag.

load ../helpers
load fixture

setup() {
  obs_setup
  tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/platform/observability/dashboards"
  export OSS_OBSERVABILITY_ROOT="$tree"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/dashboard.json"
  printf '{"uid": "9zNpieqik", "title": "Argo Rollouts", "panels": [{"id": 1}]}' >"$FAKE_CURL_FILE"
  fake curl
}

@test "it vendors the dashboard at the pinned tag and prints its sha256" {
  run "$REPO_ROOT/scripts/observability/update-rollouts-dashboard.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256=$(sha256sum "$FAKE_CURL_FILE" | cut -d' ' -f1)"* ]]
  cmp "$FAKE_CURL_FILE" "$tree/platform/observability/dashboards/argo-rollouts.json"
  grep -q "https://raw.githubusercontent.com/argoproj/argo-rollouts/v$(grep '^ARGO_ROLLOUTS_VERSION=' "$REPO_ROOT/versions.env" | cut -d= -f2)/examples/dashboard.json" "$CALLS"
}

@test "a version that is not a release tag is refused before any download" {
  run "$REPO_ROOT/scripts/observability/update-rollouts-dashboard.sh" master
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a release tag"* ]]
  refute grep -q '^curl' "$CALLS"
}

@test "a download that is not the Argo Rollouts dashboard is refused" {
  printf '{"uid": "other"}' >"$FAKE_CURL_FILE"
  run "$REPO_ROOT/scripts/observability/update-rollouts-dashboard.sh" 1.10.2
  [ "$status" -eq 1 ]
  [ ! -e "$tree/platform/observability/dashboards/argo-rollouts.json" ]
}
