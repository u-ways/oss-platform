#!/usr/bin/env bats
# Tests for scripts/policies/list-violations.sh, driven by recorded constraint JSON
# (tests/fixtures/policies/constraints.json).

load ../helpers

setup() {
  common_setup
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export FAKE_JSON="$REPO_ROOT/tests/fixtures/policies/constraints.json"
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get constraints -o json") cat "$FAKE_JSON" ;;
esac'
}

@test "every constraint is listed, sorted, with its violations" {
  run "$REPO_ROOT/scripts/policies/list-violations.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat <<'OUT'
enforce-falco-root-prevention (FalcoRootPrevention): deny, totalViolations 22, last audit 2026-12-01T17:40:12Z
  Pod guardrails-scratch/root: Container app is configured to run as root (UID: 0). Falco security policy violation.
  Deployment guardrails-scratch/api: Container init is configured to run as root (UID: 0). Falco security policy violation.
  … and 20 more (constraintViolationsLimit)
enforce-vulnerability-scanning (VulnerabilityScan): deny, totalViolations 0, last audit 2026-12-01T17:40:12Z
ns-must-have-gk (K8sRequiredLabels): warn, totalViolations 1, last audit never
  Namespace gk-demo-old: you must provide labels: {"admission"}
OUT
)" ]
}

@test "a cluster without constraints says how to apply them" {
  printf '{"items": []}\n' >"$BATS_TEST_TMPDIR/empty.json"
  export FAKE_JSON="$BATS_TEST_TMPDIR/empty.json"
  run "$REPO_ROOT/scripts/policies/list-violations.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'no constraints on the cluster; run `just apply-policies`'* ]]
}

@test "arguments are refused" {
  run "$REPO_ROOT/scripts/policies/list-violations.sh" all
  [ "$status" -ne 0 ]
  [ ! -s "$CALLS" ]
}
