#!/usr/bin/env bats
# Tests for scripts/policies/verify-policies.sh against a fake kubectl that admits every dry
# run, so the tests can steer the Rollout CRD, the scope checks and interruptions. The full
# replay is proven on the live cluster (docs/policy-guardrails.md, "Verified on").

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0 GK_AUDIT_SECONDS=0 GK_EVENT_SECONDS=0 GK_NAMESPACE_SECONDS=1
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export FAKE_ROLLOUT_CRD="" FAKE_STRAY="" FAKE_KILL_AT=""
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get crd rollouts.argoproj.io") [[ -n "$FAKE_ROLLOUT_CRD" ]] ;;
  "get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify "*)
    for ns in dp-default-demo-production-1a2b3c4d $FAKE_STRAY; do echo "$ns"; done ;;
  *" get serviceaccount default")
    if [[ -n "$FAKE_KILL_AT" ]]; then kill -TERM "$PPID"; sleep 1; fi ;;
  *) exit 0 ;;
esac'
}

verify() {
  run "$REPO_ROOT/scripts/policies/verify-policies.sh" "$@"
}

# row <status> <id>: the report has that row
row() {
  grep -qE "^$1 $2(:|$)" <<<"$output" || {
    printf 'no "%s %s" row in:\n%s\n' "$1" "$2" "$output" >&2
    return 1
  }
}

@test "without the Rollout CRD every Rollout row is SKIP and the run can pass" {
  verify
  row SKIP 'example:code-coverage/allowed-rollout\.yaml'
  row SKIP 'example:require-rollout/denied-rollout-no-strategy\.yaml'
  row SKIP deny-rollout-without-strategy
  row SKIP deny-vulnerable-image-rollout
  [[ "$output" == *"the Rollout CRD (rollouts.argoproj.io) is not installed yet"* ]]
  # every example of kind Rollout, and nothing else, is skipped
  rollouts="$(grep -l '^kind: Rollout$' "$REPO_ROOT"/policies/*/examples/*.yaml | sed -E 's|.*/policies/([^/]+)/examples/|example:\1/|' | sort)"
  [ "$(grep '^SKIP example:' <<<"$output" | sed -E 's/^SKIP ([^:]+:[^:]+):.*/\1/' | sort)" = "$rollouts" ]
}

@test "--require-rollouts turns the missing Rollout CRD into FAIL rows and a non-zero exit" {
  verify --require-rollouts
  [ "$status" -eq 1 ]
  row FAIL 'example:root-prevention/denied-rollout-root\.yaml'
  row FAIL deny-root-container-rollout
  [[ "$output" == *"the Rollout CRD (rollouts.argoproj.io) is not installed, and --require-rollouts was given"* ]]
  run ! grep -q '^SKIP example:' <<<"$output"
}

@test "every stable id appears exactly once" {
  verify
  for id in deny-vulnerable-image-deployment deny-vulnerable-image-rollout deny-missing-commit-sha-deployment \
    deny-missing-commit-sha-rollout deny-unknown-commit-sha deny-root-container-deployment \
    deny-root-container-rollout deny-root-pod deny-plain-deployment-in-production deny-rollout-without-strategy \
    deny-scale-parked-deployment allow-replicas-zero-in-production allow-deployment-outside-production \
    scope-env-labels scope-system-namespace audit-clean demo-required-labels schema-rejects-bad-parameter \
    webhooks-fail-open scope-cells-labelled scope-ignore-label denial-event denial-logged scope-config-safety-net; do
    [ "$(grep -cE "^(PASS|FAIL|SKIP) $id(:|$)" <<<"$output")" -eq 1 ]
  done
  [ "$(grep -c '^[A-Z]* example:' <<<"$output")" -eq "$(find "$REPO_ROOT/policies" -path '*/examples/*.yaml' -not -path '*/reviews/*' | wc -l)" ]
}

@test "the test namespaces carry the verify label and are deleted when the run ends" {
  verify
  for ns in guardrails-test-development guardrails-test-staging guardrails-test-production guardrails-test-unpoliced oss-platform-guardrails-test; do
    grep -A6 "name: $ns\$" "$KUBECTL_STDIN_LOG" | grep -q 'oss-platform.dev/verify: policy-guardrails'
  done
  grep -A6 'name: guardrails-test-production$' "$KUBECTL_STDIN_LOG" | grep -q 'openchoreo.dev/environment: production'
  grep -A6 'name: oss-platform-guardrails-test$' "$KUBECTL_STDIN_LOG" | grep -q 'openchoreo.dev/environment: production'
  last_create="$(grep -n '^kubectl create -f -$' "$CALLS" | tail -1 | cut -d: -f1)"
  last_delete="$(grep -n '^kubectl delete namespace -l oss-platform.dev/verify=policy-guardrails ' "$CALLS" | tail -1 | cut -d: -f1)"
  ((last_delete > last_create))
}

@test "an interrupted run still deletes its namespaces" {
  export FAKE_KILL_AT=1
  verify
  [ "$status" -ne 0 ]
  run ! grep -q '^PASS audit-clean' <<<"$output"
  grep -q '^kubectl delete namespace -l oss-platform.dev/verify=policy-guardrails --ignore-not-found --wait=true' "$CALLS"
  [ "$(grep -n '^kubectl delete namespace' "$CALLS" | tail -1 | cut -d: -f1)" -gt "$(grep -n 'get serviceaccount default' "$CALLS" | head -1 | cut -d: -f1)" ]
}

@test "leftovers of an earlier run are swept before the checks, and only this layer's" {
  verify
  first_delete="$(grep -n '^kubectl delete namespace' "$CALLS" | head -1 | cut -d: -f1)"
  first_create="$(grep -n '^kubectl create -f -$' "$CALLS" | head -1 | cut -d: -f1)"
  ((first_delete < first_create))
  [ -z "$(grep -E '^kubectl delete namespace' "$CALLS" | grep -v -- '-l oss-platform.dev/verify=policy-guardrails ' || true)" ]
}

@test "scope-env-labels reuses the shared helper: a stray label fails and names it" {
  export FAKE_STRAY=falco-system
  verify
  row FAIL scope-env-labels
  [[ "$output" == *"namespaces outside dp-* carry openchoreo.dev/environment: falco-system"* ]]
  grep -q '^kubectl get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify ' "$CALLS"
}

@test "an unknown argument is refused before any cluster call" {
  verify --now
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: verify-policies.sh [--require-rollouts]"* ]]
  [ ! -s "$CALLS" ]
}

@test "from the workstation the flag travels to the server" {
  fake hostname
  fake rsync
  fake ssh 'for a in "$@"; do [[ "$a" == -n ]] && exit 0; last=$a; done
printf "%s" "$last" >"$BATS_TEST_TMPDIR/remote-cmd"'
  run just --justfile "$REPO_ROOT/justfile" verify-policies --require-rollouts
  [ "$status" -eq 0 ]
  # the remote command is bash -c with the script quoted for the remote shell
  [[ "$(cat "$BATS_TEST_TMPDIR/remote-cmd")" == 'bash -c '*'exec\ just\ verify-policies\ --require-rollouts' ]]
}
