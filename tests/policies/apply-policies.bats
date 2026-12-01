#!/usr/bin/env bats
# Tests for scripts/policies/apply-policies.sh against a fake kubectl that plays Gatekeeper:
# two webhook pods and one audit pod, templates and constraints whose status the FAKE_*
# variables steer. The tree holds two of the repository's policies.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0 GK_RETRY_DELAYS="0 0 0 0" GK_TEMPLATE_SECONDS=5 GK_ENFORCE_SECONDS=5
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  TREE="$BATS_TEST_TMPDIR/policies"
  mkdir -p "$TREE"
  cp -R "$REPO_ROOT/policies/code-coverage" "$REPO_ROOT/policies/required-labels" "$REPO_ROOT/policies/_fixtures" "$TREE/"
  export OSS_POLICIES_DIR="$TREE" STATE="$BATS_TEST_TMPDIR/state"
  mkdir -p "$STATE"
  export FAKE_LIVE_TEMPLATES="codecoveragesimple k8srequiredlabels"
  fake kubectl '
count() { local f="$STATE/$1"; local n; n=$(($(cat "$f" 2>/dev/null || echo 0) + 1)); echo "$n" >"$f"; echo "$n"; }
pods="gk-webhook-a gk-webhook-b gk-audit"
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "-n gatekeeper-system get deployment gatekeeper-controller-manager") exit "${FAKE_NO_GATEKEEPER:-0}" ;;
  "apply --server-side --field-manager=policy-guardrails -f -")
    kind=$(yq .kind <<<"$FAKE_STDIN"); name=$(yq .metadata.name <<<"$FAKE_STDIN")
    if [[ "$kind" != ConstraintTemplate && -n "${FAKE_APPLY_ERROR:-}" ]]; then
      if (($(count "apply.$name") <= ${FAKE_APPLY_FAILS:-0})); then echo "$FAKE_APPLY_ERROR" >&2; exit 1; fi
    fi ;;
  "-n gatekeeper-system get pods -l gatekeeper.sh/operation=webhook"*) printf "gk-webhook-a\ngk-webhook-b\n" ;;
  "-n gatekeeper-system get pods -l gatekeeper.sh/operation=audit"*) echo gk-audit ;;
  "get constrainttemplate "*" -o json")
    n=$(count "template.$3")
    by=""
    for p in $pods; do
      gen=2
      if [[ "$p" == "${FAKE_LATE_POD:-}" ]] && ((n <= ${FAKE_LATE_POLLS:-999})); then continue; fi
      if [[ "$p" == "${FAKE_STALE_POD:-}" ]] && ((n <= ${FAKE_STALE_POLLS:-999})); then gen=1; fi
      err="null"
      if [[ -n "${FAKE_TEMPLATE_ERROR:-}" && "$p" == gk-webhook-a ]] && ((n <= ${FAKE_ERROR_POLLS:-999})); then
        err="[{\"code\":\"ingest_error\",\"message\":\"$FAKE_TEMPLATE_ERROR\"}]"
      fi
      by+="${by:+,}{\"id\":\"$p\",\"observedGeneration\":$gen,\"errors\":$err}"
    done
    printf "{\"metadata\":{\"name\":\"%s\",\"generation\":2},\"status\":{\"created\":true,\"byPod\":[%s]}}\n" "$3" "$by" ;;
  "wait --for=condition=Established"*) ;;
  "get "*".constraints.gatekeeper.sh "*" -o json")
    by=""
    for p in $pods; do
      enforced=true
      if [[ "$p" == "${FAKE_UNENFORCED_POD:-}" ]]; then enforced=false; fi
      by+="${by:+,}{\"id\":\"$p\",\"observedGeneration\":1,\"enforced\":$enforced}"
    done
    printf "{\"metadata\":{\"generation\":1},\"spec\":{\"enforcementAction\":\"deny\"},\"status\":{\"byPod\":[%s]}}\n" "$by" ;;
  "get constrainttemplates -l app.kubernetes.io/component=policy-guardrails -o name")
    for t in $FAKE_LIVE_TEMPLATES; do echo "constrainttemplate.templates.gatekeeper.sh/$t"; done ;;
  "get constrainttemplate "*" -o jsonpath={.metadata.generation}") echo 2 ;;
  "delete constrainttemplate "*) ;;
esac'
}

apply() {
  run "$REPO_ROOT/scripts/policies/apply-policies.sh"
}

# applied <kind>: the names applied with that kind, in order
applied() {
  awk -v kind="$1" '/^kind: / { k = $2 } /^  name: / && k == kind { print $2 }' "$KUBECTL_STDIN_LOG" 2>/dev/null || true
}

@test "templates, then constraints, are applied server-side with the layer's manager and labels" {
  apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"code-coverage        codecoveragesimple       enforce-code-coverage-simple         deny    3/3       2/1"* ]]
  [ "$(applied ConstraintTemplate | tr '\n' ' ')" = "codecoveragesimple k8srequiredlabels " ]
  [ "$(applied CodeCoverageSimple)" = enforce-code-coverage-simple ]
  [ "$(applied K8sRequiredLabels)" = ns-must-have-gk ]
  run ! grep -q -- '--force-conflicts' "$CALLS"
  [ "$(grep -c '^kubectl apply --server-side --field-manager=policy-guardrails -f -$' "$CALLS")" -eq 4 ]
  [ "$(grep -c 'app.kubernetes.io/component: policy-guardrails' "$KUBECTL_STDIN_LOG")" -eq 4 ]
  [ "$(grep -c 'app.kubernetes.io/part-of: oss-platform' "$KUBECTL_STDIN_LOG")" -eq 4 ]
  # every template is applied and loaded before the first constraint
  first_constraint="$(grep -n 'constraints.gatekeeper.sh .* -o json$' "$CALLS" | head -1 | cut -d: -f1)"
  last_established="$(grep -n '^kubectl wait --for=condition=Established' "$CALLS" | tail -1 | cut -d: -f1)"
  ((last_established < first_constraint))
}

@test "a template error is printed and no constraint is applied" {
  export FAKE_TEMPLATE_ERROR="rego_parse_error: unexpected eof token"
  apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"ConstraintTemplate codecoveragesimple failed in Gatekeeper: gk-webhook-a: rego_parse_error: unexpected eof token"* ]]
  [ -z "$(applied CodeCoverageSimple)$(applied K8sRequiredLabels)" ]
}

@test "phase 1 waits until every webhook pod has loaded the template" {
  export FAKE_LATE_POD=gk-webhook-b FAKE_LATE_POLLS=3
  apply
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/template.codecoveragesimple")" -ge 4 ]
}

@test "a webhook pod that never loads the template stops the apply before any constraint" {
  export FAKE_LATE_POD=gk-webhook-b GK_TEMPLATE_SECONDS=0
  apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"timed out after 0s waiting for ConstraintTemplate codecoveragesimple (not loaded at generation 2 by gk-webhook-b)"* ]]
  [ -z "$(applied CodeCoverageSimple)$(applied K8sRequiredLabels)" ]
}

@test "an error left from an older generation is waited out, not reported" {
  # a re-run after a fix: the first poll still shows gk-webhook-a's entry for the broken
  # generation 1 with its compile error; the next poll shows generation 2 without errors
  export FAKE_STALE_POD=gk-webhook-a FAKE_STALE_POLLS=1 FAKE_ERROR_POLLS=1 \
    FAKE_TEMPLATE_ERROR="rego_parse_error: unexpected eof token"
  apply
  [ "$status" -eq 0 ]
  [[ "$output" != *"failed in Gatekeeper"* ]]
  [ "$(cat "$STATE/template.codecoveragesimple")" -ge 2 ]
  [ "$(applied CodeCoverageSimple)" = enforce-code-coverage-simple ]
}

@test "a webhook pod at an older generation is not enough" {
  export FAKE_STALE_POD=gk-webhook-a GK_TEMPLATE_SECONDS=0
  apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"not loaded at generation 2 by gk-webhook-a"* ]]
}

@test "a constraint whose template Gatekeeper does not know yet is retried and then applied" {
  export FAKE_APPLY_ERROR='error: resource mapping not found for name: "enforce-code-coverage-simple": no matches for kind "CodeCoverageSimple" in version "constraints.gatekeeper.sh/v1beta1"' FAKE_APPLY_FAILS=2
  apply
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/apply.enforce-code-coverage-simple")" -eq 3 ]
  [[ "$output" == *"CodeCoverageSimple enforce-code-coverage-simple: template not known yet, retrying in 0s"* ]]
}

@test "five failed attempts name the constraint" {
  export FAKE_APPLY_ERROR='Error from server: admission webhook "validation.gatekeeper.sh" denied the request: StatusCode: 422' FAKE_APPLY_FAILS=9
  apply
  [ "$status" -ne 0 ]
  [ "$(cat "$STATE/apply.enforce-code-coverage-simple")" -eq 5 ]
  [[ "$output" == *"cannot apply CodeCoverageSimple enforce-code-coverage-simple after 5 attempts"* ]]
}

@test "any other error, such as a field conflict, fails at once and names the constraint" {
  export FAKE_APPLY_ERROR='error: Apply failed with 1 conflict: conflict with "capstone-golden-path": .spec.parameters.coverageData.abcdef1' FAKE_APPLY_FAILS=9
  apply
  [ "$status" -ne 0 ]
  [ "$(cat "$STATE/apply.enforce-code-coverage-simple")" -eq 1 ]
  [[ "$output" == *'cannot apply CodeCoverageSimple enforce-code-coverage-simple: error: Apply failed with 1 conflict: conflict with "capstone-golden-path"'* ]]
}

@test "a constraint that a Gatekeeper pod does not enforce times out naming the pod" {
  export FAKE_UNENFORCED_POD=gk-audit GK_ENFORCE_SECONDS=0
  apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"waiting for CodeCoverageSimple enforce-code-coverage-simple to be enforced (not enforced at generation 1 by gk-audit)"* ]]
}

@test "pruning deletes only labelled templates that left the repository" {
  export FAKE_LIVE_TEMPLATES="codecoveragesimple k8srequiredlabels oldpolicy"
  apply
  [ "$status" -eq 0 ]
  [ "$(grep '^kubectl delete' "$CALLS")" = "kubectl delete constrainttemplate oldpolicy --wait=true --timeout=60s" ]
  grep -q '^kubectl get constrainttemplates -l app.kubernetes.io/component=policy-guardrails -o name$' "$CALLS"
}

@test "without Gatekeeper the apply stops before any write" {
  export FAKE_NO_GATEKEEPER=1
  apply
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just install-gatekeeper` first'* ]]
  run ! grep -q '^kubectl apply' "$CALLS"
}
