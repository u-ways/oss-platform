#!/usr/bin/env bats
# Tests for scripts/policies/verify-policies.sh against a fake kubectl that answers from recorded
# JSON of a healthy cluster and admits every dry run (FAKE_DENY_IMAGE denies one image), so the
# tests can steer the Rollout CRD, the webhook, scope and audit checks, and interruptions. The
# full replay is proven on the live cluster (docs/policy-guardrails.md, "Verified on").

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0 GK_AUDIT_SECONDS=0 GK_EVENT_SECONDS=0 GK_NAMESPACE_SECONDS=1
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export FAKE_ROLLOUT_CRD="" FAKE_STRAY="" FAKE_KILL_AT="" FAKE_MUTATING="" FAKE_DENY_IMAGE="" FAKE_CONSTRAINTS_FAIL=""
  # recorded state of a healthy cluster; each test changes one thing
  export FAKE_VERIFY_NAMESPACES="guardrails-test-development guardrails-test-staging guardrails-test-production guardrails-test-unpoliced oss-platform-guardrails-test"
  export FAKE_IGNORE_NAMESPACES=gatekeeper-system
  export FAKE_WEBHOOKS='{"webhooks":[{"name":"validation.gatekeeper.sh","failurePolicy":"Ignore","timeoutSeconds":3},{"name":"check-ignore-label.gatekeeper.sh","failurePolicy":"Ignore","timeoutSeconds":3}]}'
  export FAKE_BINDINGS='{"items":[{"metadata":{"namespace":"default","name":"demo-production","creationTimestamp":"2026-12-01T00:00:00Z"},"spec":{"environment":"production"},"status":{"namespace":"dp-default-demo-production-1a2b3c4d"}}]}'
  export FAKE_NAMESPACES='{"items":[{"metadata":{"name":"default","labels":{"openchoreo.dev/control-plane":"true"}}},{"metadata":{"name":"dp-default-demo-production-1a2b3c4d","labels":{"openchoreo.dev/environment":"production"}}}]}'
  export FAKE_CONSTRAINTS='{"items":[{"metadata":{"name":"enforce-falco-root-prevention"},"status":{"auditTimestamp":"9999-12-31T00:00:00Z","totalViolations":0}}]}'
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get crd rollouts.argoproj.io") [[ -n "$FAKE_ROLLOUT_CRD" ]] ;;
  "get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify "*)
    for ns in dp-default-demo-production-1a2b3c4d $FAKE_STRAY; do echo "$ns"; done ;;
  "get namespaces -l oss-platform.dev/verify=policy-guardrails "*)
    for ns in $FAKE_VERIFY_NAMESPACES; do echo "$ns"; done ;;
  "get namespaces -l admission.gatekeeper.sh/ignore "*)
    for ns in $FAKE_IGNORE_NAMESPACES; do echo "$ns"; done ;;
  "get validatingwebhookconfiguration gatekeeper-validating-webhook-configuration -o json") printf "%s\n" "$FAKE_WEBHOOKS" ;;
  "get mutatingwebhookconfigurations -l gatekeeper.sh/system=yes -o name") if [[ -n "$FAKE_MUTATING" ]]; then echo "$FAKE_MUTATING"; fi ;;
  "get projectreleasebindings.openchoreo.dev -A -o json") printf "%s\n" "$FAKE_BINDINGS" ;;
  "get namespaces -o json") printf "%s\n" "$FAKE_NAMESPACES" ;;
  "get constraints -o json")
    if [[ -n "$FAKE_CONSTRAINTS_FAIL" ]]; then echo "error: the server does not have a resource type \"constraints\"" >&2; exit 1; fi
    printf "%s\n" "$FAKE_CONSTRAINTS" ;;
  "create --dry-run=server -f -")
    if [[ -n "$FAKE_DENY_IMAGE" && "$FAKE_STDIN" == *"image: $FAKE_DENY_IMAGE"* ]]; then
      printf "Error from server (Forbidden): error when creating \"STDIN\": admission webhook \"validation.gatekeeper.sh\" denied the request: [enforce-vulnerability-scanning] Image %s has 2 critical CVEs, exceeding maximum allowed (0)\n[enforce-vulnerability-scanning] Image %s has 4 high severity CVEs, exceeding maximum allowed (3)\n" "$FAKE_DENY_IMAGE" "$FAKE_DENY_IMAGE" >&2
      exit 1
    fi ;;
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

@test "the test namespaces carry the verify label and are deleted by name when the run ends" {
  verify
  for ns in guardrails-test-development guardrails-test-staging guardrails-test-production guardrails-test-unpoliced oss-platform-guardrails-test; do
    grep -A6 "name: $ns\$" "$KUBECTL_STDIN_LOG" | grep -q 'oss-platform.dev/verify: policy-guardrails'
  done
  grep -A6 'name: guardrails-test-production$' "$KUBECTL_STDIN_LOG" | grep -q 'openchoreo.dev/environment: production'
  grep -A6 'name: oss-platform-guardrails-test$' "$KUBECTL_STDIN_LOG" | grep -q 'openchoreo.dev/environment: production'
  last_create="$(grep -n '^kubectl create -f -$' "$CALLS" | tail -1 | cut -d: -f1)"
  last_delete="$(grep -n '^kubectl delete namespace ' "$CALLS" | tail -1 | cut -d: -f1)"
  ((last_delete > last_create))
  [ "$(grep '^kubectl delete namespace ' "$CALLS" | tail -1)" = "kubectl delete namespace guardrails-test-development guardrails-test-staging guardrails-test-production guardrails-test-unpoliced oss-platform-guardrails-test --ignore-not-found --wait=true --timeout=1s" ]
  # never by label: a label alone must not be able to delete a namespace
  run ! grep -q -- '^kubectl delete namespace .*-l ' "$CALLS"
}

@test "an interrupted run still deletes its namespaces" {
  export FAKE_KILL_AT=1
  verify
  [ "$status" -ne 0 ]
  run ! grep -q '^PASS audit-clean' <<<"$output"
  grep -q '^kubectl delete namespace guardrails-test-development .*--ignore-not-found --wait=true' "$CALLS"
  [ "$(grep -n '^kubectl delete namespace' "$CALLS" | tail -1 | cut -d: -f1)" -gt "$(grep -n 'get serviceaccount default' "$CALLS" | head -1 | cut -d: -f1)" ]
}

@test "leftovers of an earlier run are swept before the checks; other labelled namespaces are kept" {
  # a real production cell and a hand-made namespace that carry the verify label are never deleted
  export FAKE_VERIFY_NAMESPACES="guardrails-test-staging guardrails-leftover dp-default-demo-production-1a2b3c4d"
  verify
  first_delete="$(grep -n '^kubectl delete namespace' "$CALLS" | head -1 | cut -d: -f1)"
  first_create="$(grep -n '^kubectl create -f -$' "$CALLS" | head -1 | cut -d: -f1)"
  ((first_delete < first_create))
  [ "$(grep '^kubectl delete namespace' "$CALLS" | head -1)" = "kubectl delete namespace guardrails-test-staging --ignore-not-found --wait=true --timeout=1s" ]
  [[ "$output" == *"sweeping namespace guardrails-test-staging left by an earlier run"* ]]
  [[ "$output" == *"not deleting namespace guardrails-leftover: it carries oss-platform.dev/verify=policy-guardrails but is not one of this layer's test namespaces"* ]]
  [[ "$output" == *"not deleting namespace dp-default-demo-production-1a2b3c4d: it carries"* ]]
  run ! grep -qE '^kubectl delete namespace .*(guardrails-leftover|dp-default-demo-production-1a2b3c4d)' "$CALLS"
}

@test "scope-env-labels reuses the shared helper: a stray label fails and names it" {
  export FAKE_STRAY=falco-system
  verify
  row FAIL scope-env-labels
  [[ "$output" == *"namespaces outside dp-* carry openchoreo.dev/environment: falco-system"* ]]
  grep -q '^kubectl get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify ' "$CALLS"
}

@test "with a healthy recorded state the webhook, scope and audit rows pass" {
  verify
  for id in webhooks-fail-open scope-env-labels scope-cells-labelled scope-ignore-label audit-clean; do
    row PASS "$id"
  done
}

@test "a stray ignore label fails scope-ignore-label and names the namespace" {
  export FAKE_IGNORE_NAMESPACES="gatekeeper-system team-x"
  verify
  [ "$status" -eq 1 ]
  row FAIL scope-ignore-label
  [[ "$output" == *"FAIL scope-ignore-label: namespaces other than gatekeeper-system carry admission.gatekeeper.sh/ignore: team-x"* ]]
}

@test "a webhook that fails closed fails webhooks-fail-open" {
  export FAKE_WEBHOOKS='{"webhooks":[{"name":"validation.gatekeeper.sh","failurePolicy":"Ignore","timeoutSeconds":3},{"name":"check-ignore-label.gatekeeper.sh","failurePolicy":"Fail","timeoutSeconds":3}]}'
  verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL webhooks-fail-open: check-ignore-label.gatekeeper.sh is Fail with 3 s, not Ignore with 3 s"* ]]
}

@test "a Gatekeeper mutating webhook fails webhooks-fail-open" {
  export FAKE_MUTATING=mutatingwebhookconfiguration.admissionregistration.k8s.io/gatekeeper-mutating-webhook-configuration
  verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL webhooks-fail-open: a Gatekeeper mutating webhook is installed: mutatingwebhookconfiguration.admissionregistration.k8s.io/gatekeeper-mutating-webhook-configuration"* ]]
}

@test "a relabelled cell and an unlabelled dp-* namespace fail scope-cells-labelled, naming both" {
  export FAKE_BINDINGS='{"items":[{"metadata":{"namespace":"default","name":"smoke-staging","creationTimestamp":"2026-12-01T00:00:00Z"},"spec":{"environment":"staging"},"status":{"namespace":"dp-default-smoke-staging-80dc4d8c"}}]}'
  export FAKE_NAMESPACES='{"items":[{"metadata":{"name":"dp-default-smoke-staging-80dc4d8c","labels":{"openchoreo.dev/environment":"none"}}},{"metadata":{"name":"dp-default-orphan-staging-0a0b0c0d","labels":{}}}]}'
  verify
  [ "$status" -eq 1 ]
  row FAIL scope-cells-labelled
  [[ "$output" == *"the cell dp-default-smoke-staging-80dc4d8c of binding default/smoke-staging carries openchoreo.dev/environment=none, not staging"* ]]
  [[ "$output" == *"namespace dp-default-orphan-staging-0a0b0c0d carries no openchoreo.dev/environment"* ]]
}

@test "bindings that cannot be evaluated fail scope-cells-labelled instead of passing it" {
  export FAKE_BINDINGS=""
  verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL scope-cells-labelled: cannot evaluate the bindings and namespaces"* ]]
}

@test "audit-clean fails on any totalViolations and lists the violations as detail" {
  export FAKE_CONSTRAINTS='{"items":[{"metadata":{"name":"enforce-code-coverage-simple"},"status":{"auditTimestamp":"9999-12-31T00:00:00Z","totalViolations":0}},{"metadata":{"name":"enforce-falco-root-prevention"},"status":{"auditTimestamp":"9999-12-31T00:00:00Z","totalViolations":2,"violations":[{"kind":"Pod","namespace":"guardrails-scratch","name":"root","message":"Container app is configured to run as root (UID: 0). Falco security policy violation."}]}}]}'
  verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL audit-clean: audit violations: enforce-falco-root-prevention (2)"* ]]
  [[ "$output" == *"enforce-falco-root-prevention: Pod guardrails-scratch/root: Container app is configured to run as root (UID: 0)."* ]]
}

@test "audit-clean fails on totalViolations even without a violation listing" {
  export FAKE_CONSTRAINTS='{"items":[{"metadata":{"name":"enforce-falco-root-prevention"},"status":{"auditTimestamp":"9999-12-31T00:00:00Z","totalViolations":1}}]}'
  verify
  [[ "$output" == *"FAIL audit-clean: audit violations: enforce-falco-root-prevention (1)"* ]]
}

@test "audit-clean fails when no constraint exists or none can be read" {
  export FAKE_CONSTRAINTS='{"apiVersion":"v1","items":[],"kind":"List"}'
  verify
  [[ "$output" == *'FAIL audit-clean: no constraints exist; run `just apply-policies`'* ]]
  export FAKE_CONSTRAINTS_FAIL=1
  verify
  [[ "$output" == *"FAIL audit-clean: cannot read the constraints within 0s"* ]]
}

@test "a passing named denial shows Gatekeeper's tagged lines under its row" {
  export FAKE_DENY_IMAGE=httpd:2.4
  verify
  row PASS deny-vulnerable-image-deployment
  [ "$(grep -A2 '^PASS deny-vulnerable-image-deployment$' <<<"$output" | tail -2)" = "$(printf '%s\n' \
    '    [enforce-vulnerability-scanning] Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)' \
    '    [enforce-vulnerability-scanning] Image httpd:2.4 has 4 high severity CVEs, exceeding maximum allowed (3)')" ]
  # example rows carry no detail
  [ "$(grep -A1 '^PASS example:vulnerability-scan/denied-deployment-vulnerable.yaml$' <<<"$output" | tail -1 | cut -c1-4)" != "    " ]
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
