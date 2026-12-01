#!/usr/bin/env bats
# Tests for verify-progressive-delivery (the spec's "Read-only verification with stable check
# ids") with a fake cluster, plugin, Prometheus and dashboard: one row per check id, JSON rows with
# VERIFY_ROWS, and a FAIL row for a broken controller.
# covers: scripts/progressive-delivery/verify-progressive-delivery.sh
# covers: scripts/progressive-delivery/verify-lib.sh

load ../helpers
load fixture

IDS="rollouts-crds controller-available dashboard-available plugin-version dashboard-api dashboard-read-only dashboard-ingress-policy analysis-template pod-monitor component-type agent-rbac rollouts-metrics production-rollouts-healthy"

setup() {
  pd_setup
  fake kubectl "source '$REPO_ROOT/tests/progressive-delivery/fixtures/fake-verify.bash'"
  fake kubectl-argo-rollouts 'printf "kubectl-argo-rollouts: v1.10.2+be8a622\n  BuildDate: x\n"'
  fake curl 'echo "{}"'
  # The PromQL runner answers "<labels>\t<value>"; the fake tree keeps everything else real.
  tree="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$tree"
  cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/platform" "$REPO_ROOT/versions.env" "$tree/"
  printf '#!/usr/bin/env bash\nprintf "{}\\t1\\n"\n' >"$tree/scripts/observability/promql.sh"
  VERIFY="$tree/scripts/progressive-delivery/verify-progressive-delivery.sh"
}

@test "a healthy layer prints one PASS row per check id, in order, and exits zero" {
  run "$VERIFY"
  [ "$status" -eq 0 ]
  [ "$(grep -E '^(PASS|FAIL)' <<<"$output" | cut -d' ' -f2 | tr -d ':' | paste -sd' ')" = "$IDS" ]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 13 ]
}

@test "with VERIFY_ROWS set it appends one JSON row per check id" {
  VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl" run "$VERIFY"
  [ "$status" -eq 0 ]
  [ "$(jq -r .check "$BATS_TEST_TMPDIR/rows.jsonl" | paste -sd' ')" = "$IDS" ]
  [ "$(jq -r .status "$BATS_TEST_TMPDIR/rows.jsonl" | sort -u)" = pass ]
}

@test "a controller with no available replica fails controller-available and the run" {
  FAKE_BROKEN=controller-available run "$VERIFY"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL controller-available: deployment argo-rollouts/argo-rollouts has 0 available replicas"* ]]
  [[ "$output" == *"12 passed, 1 failed"* ]]
}

@test "a plugin of another version fails plugin-version" {
  fake kubectl-argo-rollouts 'echo "kubectl-argo-rollouts: v1.9.0"'
  run "$VERIFY"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL plugin-version: the plugin is v1.9.0, ARGO_ROLLOUTS_VERSION is 1.10.2"* ]]
}

@test "a production Rollout that is not Healthy fails its row" {
  FAKE_BROKEN=production-rollouts-healthy run "$VERIFY"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL production-rollouts-healthy: not Healthy: dp-p/r Degraded"* ]]
}

@test "missing CRDs fail rollouts-crds" {
  FAKE_BROKEN=rollouts-crds run "$VERIFY"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL rollouts-crds: not Established: rollouts.argoproj.io"* ]]
}
