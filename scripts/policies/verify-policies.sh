#!/usr/bin/env bash
# Prove the policy guardrails on the live cluster (design D9 of add-policy-guardrails). Every
# check prints one PASS, FAIL or SKIP row with a stable id (scripts/lib/report.sh; with
# VERIFY_ROWS set it also writes the rows `just verify` collects), and every check runs even
# after another fails:
#
#   gatekeeper-ready              two webhook pods and one audit pod Ready
#   policies-enforced             every constraint under policies/ enforced by every pod
#   webhooks-fail-open            both validating webhooks Ignore with 3 s; no mutating webhook
#   scope-env-labels              no namespace outside dp-* carries openchoreo.dev/environment
#                                 (throwaway namespaces labelled oss-platform.dev/verify aside)
#   scope-cells-labelled          every binding's cell carries its environment; every dp-* has one
#   scope-ignore-label            only gatekeeper-system carries admission.gatekeeper.sh/ignore
#   demo-required-labels          gk-demo-unlabelled denied, gk-demo-labelled admitted
#   schema-rejects-bad-parameter  maxHighCVEs: "three" rejected by the API server
#   example:<policy>/<file>       every top-level example replayed with a server dry run in a
#                                 test namespace labelled like its fixture: allowed admitted,
#                                 denied rejected by its own constraint only
#   deny-…, allow-…               the capstone's named checks (design D8), from the same replays;
#                                 a passing deny-… row is followed by Gatekeeper's denial lines,
#                                 indented, each tagged [<constraint>]
#   deny-scale-parked-deployment  kubectl scale of a parked production Deployment denied
#   denial-event, denial-logged   the root denial as a FailedAdmission Event and a log line
#   scope-system-namespace        a privileged, unscanned, plain Deployment admitted in
#                                 openchoreo-data-plane
#   scope-config-safety-net       the same admitted in oss-platform-guardrails-test, which is
#                                 labelled production but excluded by the Gatekeeper Config
#   audit-clean                   an audit run after the start covers every constraint, and every
#                                 totalViolations is 0 (no constraint, or none readable, fails)
#
# Examples of kind Rollout are SKIP while the Rollout CRD is absent, or FAIL with
# --require-rollouts. The test namespaces carry oss-platform.dev/verify=policy-guardrails; a
# trap deletes them on exit, Ctrl+C or TERM, and the next run sweeps any that survived. Both
# delete by name, and only the five names below: any other namespace that carries the label is
# logged and kept.
#
# Usage: scripts/policies/verify-policies.sh [--require-rollouts]
# Environment: VERIFY_ROWS (scripts/lib/report.sh); GK_AUDIT_SECONDS (180), GK_EVENT_SECONDS
#   (30), GK_NAMESPACE_SECONDS (120) shorten the waits in tests; OSS_POLICIES_DIR (tests)
# Exit codes: 0 every check passed or was skipped; 1 a check failed, or a usage error.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/policies/lib.sh
source "$ROOT/scripts/policies/lib.sh"

AUDIT_SECONDS="${GK_AUDIT_SECONDS:-180}"
EVENT_SECONDS="${GK_EVENT_SECONDS:-30}"
NAMESPACE_SECONDS="${GK_NAMESPACE_SECONDS:-120}"
ROLLOUT_CRD=rollouts.argoproj.io
TEST_NAMESPACES=(guardrails-test-development guardrails-test-staging guardrails-test-production
  guardrails-test-unpoliced oss-platform-guardrails-test)
ROOT_CONSTRAINT=enforce-falco-root-prevention
ROOT_EXAMPLE=root-prevention/denied-deployment-unset-uid
SYSTEM_NAMESPACE=openchoreo-data-plane
WEBHOOK_CONFIG=gatekeeper-validating-webhook-configuration

require_rollouts=""
while (($#)); do
  case "$1" in
    --require-rollouts) require_rollouts=1 ;;
    *) die "usage: verify-policies.sh [--require-rollouts]" ;;
  esac
  shift
done

declare -A RESULT=()

# --- helpers -----------------------------------------------------------------------------------

# verify_namespaces: the names of the namespaces that carry this layer's verify label
verify_namespaces() {
  kubectl get namespaces -l "$VERIFY_LABEL" -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}'
}

# is_test_namespace <name>: true for the namespaces this script creates
is_test_namespace() {
  local ns
  for ns in "${TEST_NAMESPACES[@]}"; do
    [[ "$1" != "$ns" ]] || return 0
  done
  return 1
}

# delete_test_namespaces: delete, by name, those of this script's namespaces that carry the verify
# label, and wait until they are gone. The label finds them and the name list decides, so a
# namespace that merely carries the label (a real cell, say) is never deleted.
delete_test_namespaces() {
  local names=() name out="" attempt
  for attempt in 1 2 3; do
    if out="$(verify_namespaces 2>/dev/null)"; then break; fi
    out=""
    ((attempt == 3)) || sleep "$KUBE_POLL_INTERVAL"
  done
  while IFS= read -r name; do
    if [[ -n "$name" ]] && is_test_namespace "$name"; then names+=("$name"); fi
  done <<<"$out"
  ((${#names[@]} > 0)) || return 0
  kubectl delete namespace "${names[@]}" --ignore-not-found --wait=true \
    --timeout="${NAMESPACE_SECONDS}s" >/dev/null 2>&1 || true
}

# cleanup [status]: delete the test namespaces, then exit with the status (default: the last one)
cleanup() {
  local status=${1:-$?}
  trap - EXIT INT TERM
  delete_test_namespaces
  exit "$status"
}

# namespace_manifest <name> [environment]: a throwaway Namespace with the verify label
namespace_manifest() {
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: %s\n  labels:\n    %s: %s\n' \
    "$1" "${VERIFY_LABEL%%=*}" "${VERIFY_LABEL#*=}"
  if [[ -n "${2:-}" ]]; then printf '    %s: %s\n' "$ENV_NAMESPACE_LABEL" "$2"; fi
}

# test_environment <namespace>: the environment label a test namespace carries
test_environment() {
  case "$1" in
    guardrails-test-development) echo development ;;
    guardrails-test-staging) echo staging ;;
    guardrails-test-production | oss-platform-guardrails-test) echo production ;;
    *) ;;
  esac
}

create_test_namespaces() {
  local ns deadline
  for ns in "${TEST_NAMESPACES[@]}"; do
    namespace_manifest "$ns" "$(test_environment "$ns")" | kubectl create -f - >/dev/null ||
      die "cannot create test namespace $ns"
  done
  # Pods are admitted only once the namespace's default ServiceAccount exists
  deadline=$((SECONDS + NAMESPACE_SECONDS))
  for ns in "${TEST_NAMESPACES[@]}"; do
    until kubectl -n "$ns" get serviceaccount default >/dev/null 2>&1; do
      ((SECONDS < deadline)) || die "the default ServiceAccount of $ns did not appear within ${NAMESPACE_SECONDS}s"
      sleep "$KUBE_POLL_INTERVAL"
    done
  done
}

# sweep_leftovers: delete the test namespaces an earlier run left behind and log each one; log,
# and keep, any other namespace that carries the verify label
sweep_leftovers() {
  local name
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    if is_test_namespace "$name"; then
      log "sweeping namespace $name left by an earlier run"
    else
      log "not deleting namespace $name: it carries $VERIFY_LABEL but is not one of this layer's test namespaces"
    fi
  done < <(verify_namespaces || true)
  delete_test_namespaces
}

# own_constraint <policy dir>
own_constraint() {
  yq '.metadata.name' "$1/constraint.yaml"
}

# replay <example file> <own constraint>: submit the example as a new object (a server dry run
# of create, so a matching object that already exists can never turn the request into a no-op)
# in the namespace its fixture maps to; print "pass", "skip <reason>" or "fail <reason>" on the
# first line. A denied example that passed is followed by Gatekeeper's denial lines, each
# "[<constraint>] <message>".
replay() {
  local file=$1 own=$2 kind ns target out status=0 tags
  kind="$(yq '.kind' "$file")"
  if [[ "$kind" == Rollout && -z "$ROLLOUTS" ]]; then
    if [[ -n "$require_rollouts" ]]; then
      echo "fail the Rollout CRD ($ROLLOUT_CRD) is not installed, and --require-rollouts was given"
    else
      echo "skip the Rollout CRD ($ROLLOUT_CRD) is not installed yet"
    fi
    return 0
  fi
  if [[ "$kind" == Namespace ]]; then
    out="$(kubectl create --dry-run=server -f "$file" 2>&1)" || status=$?
  else
    ns="$(yq '.metadata.namespace' "$file")"
    target="$(test_namespace_for "$ns")" || {
      echo "fail $ns is not a fixture namespace"
      return 0
    }
    out="$(NS="$target" yq '.metadata.namespace = strenv(NS)' "$file" | kubectl create --dry-run=server -f - 2>&1)" || status=$?
  fi
  tags="$(denial_tags <<<"$out" | paste -sd ' ' -)"
  case "${file##*/}" in
    allowed-*)
      if ((status == 0)); then echo pass; else echo "fail an allowed example was rejected: ${out%%$'\n'*}"; fi
      ;;
    denied-*)
      if ((status == 0)); then
        echo "fail a denied example was admitted"
      elif [[ "$tags" == "$own" ]]; then
        echo pass
        denial_lines <<<"$out"
      elif [[ -z "$tags" ]]; then
        echo "fail rejected without a Gatekeeper denial: ${out%%$'\n'*}"
      else
        echo "fail denied by [$tags], expected only [$own]"
      fi
      ;;
  esac
}

# result <key>: replay a stored result as a check (pass returns 0, fail prints the reason)
result() {
  local value=${RESULT[$1]:-"fail no result for $1"}
  [[ "$value" == pass ]] && return 0
  printf '%s\n' "${value#fail }"
  return 1
}

# report_result <id> <key>: one row for a stored replay result
report_result() {
  local value=${RESULT[$2]:-}
  if [[ "$value" == skip* ]]; then
    skip_check "$1" "${value#skip }"
  else
    check "$1" result "$2"
  fi
}

# --- checks ------------------------------------------------------------------------------------

check_gatekeeper_ready() {
  local webhook audit selector
  webhook="$(gk_pods "$GK_WEBHOOK_SELECTOR" | sed '/^$/d' | wc -l)"
  audit="$(gk_pods "$GK_AUDIT_SELECTOR" | sed '/^$/d' | wc -l)"
  for selector in "$GK_WEBHOOK_SELECTOR" "$GK_AUDIT_SELECTOR"; do
    kubectl -n "$GK_NS" wait --for=condition=Ready pod -l "$selector" --timeout=60s >/dev/null 2>&1 ||
      { echo "the Gatekeeper pods labelled $selector are not Ready; run \`just install-gatekeeper\`"; return 1; }
  done
  ((webhook == 2 && audit == 1)) ||
    { echo "expected 2 webhook pods and 1 audit pod Running, found $webhook and $audit"; return 1; }
}

check_policies_enforced() {
  local dir kind name state status=0
  for dir in "${DIRS[@]}"; do
    kind="$(yq '.kind' "$dir/constraint.yaml")"
    name="$(yq '.metadata.name' "$dir/constraint.yaml")"
    state="$(constraint_state "$kind" "$name")"
    if [[ "$state" != ready ]]; then
      printf '%s %s: %s; run %s\n' "$kind" "$name" "${state#waiting: }" "\`just apply-policies\`"
      status=1
    fi
  done
  return "$status"
}

check_webhooks_fail_open() {
  local json bad mutating
  json="$(kubectl get validatingwebhookconfiguration "$WEBHOOK_CONFIG" -o json 2>/dev/null)" ||
    { echo "ValidatingWebhookConfiguration $WEBHOOK_CONFIG not found"; return 1; }
  bad="$(jq -r '[.webhooks[] | select(.failurePolicy != "Ignore" or .timeoutSeconds != 3)
    | "\(.name) is \(.failurePolicy) with \(.timeoutSeconds) s"] | join("; ")' <<<"$json")"
  [[ -z "$bad" ]] || { echo "$bad, not Ignore with 3 s"; return 1; }
  jq -e '[.webhooks[].name] | sort == ["check-ignore-label.gatekeeper.sh", "validation.gatekeeper.sh"]' <<<"$json" >/dev/null ||
    { echo "expected the webhooks validation.gatekeeper.sh and check-ignore-label.gatekeeper.sh"; return 1; }
  mutating="$(kubectl get mutatingwebhookconfigurations -l gatekeeper.sh/system=yes -o name)" || return 1
  [[ -z "$mutating" ]] || { echo "a Gatekeeper mutating webhook is installed: ${mutating//$'\n'/ }"; return 1; }
}

check_scope_env_labels() {
  local stray
  stray="$(stray_environment_namespaces)" || { echo "cannot list namespaces"; return 1; }
  [[ -z "$stray" ]] || {
    echo "namespaces outside dp-* carry $ENV_NAMESPACE_LABEL: ${stray//$'\n'/ }"
    return 1
  }
}

check_scope_cells_labelled() {
  local bindings namespaces problems
  bindings="$(kubectl get projectreleasebindings.openchoreo.dev -A -o json)" ||
    { echo "cannot list ProjectReleaseBindings"; return 1; }
  namespaces="$(kubectl get namespaces -o json)" || { echo "cannot list namespaces"; return 1; }
  # a jq error must fail the check: an empty problem list would otherwise read as a pass
  problems="$(jq -rn --argjson b "$bindings" --argjson n "$namespaces" --arg label "$ENV_NAMESPACE_LABEL" \
    --arg pattern "$ENV_NAMESPACE_PATTERN" '
    ([$n.items[] | {key: .metadata.name, value: (.metadata.labels // {})}] | from_entries) as $ns
    | ([$b.items[] | . as $x | ($x.status.namespace // "") as $cell
        | "\($x.metadata.namespace)/\($x.metadata.name)" as $ref
        | if $cell == "" then
            (if (now - ($x.metadata.creationTimestamp | fromdateiso8601)) > 60
             then "binding \($ref) has no status.namespace after 60 s" else empty end)
          elif ($ns[$cell] == null) then "the cell \($cell) of binding \($ref) does not exist"
          elif ($ns[$cell][$label] != $x.spec.environment) then
            "the cell \($cell) of binding \($ref) carries \($label)=\($ns[$cell][$label] // "nothing"), not \($x.spec.environment)"
          else empty end]
      + [$ns | to_entries[] | select((.key | test($pattern)) and (.value[$label] == null))
        | "namespace \(.key) carries no \($label)"])
    | join("; ")' 2>&1)" || { echo "cannot evaluate the bindings and namespaces: ${problems%%$'\n'*}"; return 1; }
  [[ -z "$problems" ]] || { echo "$problems"; return 1; }
}

check_scope_ignore_label() {
  local names
  names="$(kubectl get namespaces -l admission.gatekeeper.sh/ignore -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')" ||
    return 1
  names="$(grep -vx "$GK_NS" <<<"$names" | sed '/^$/d' || true)"
  [[ -z "$names" ]] || {
    echo "namespaces other than $GK_NS carry admission.gatekeeper.sh/ignore: ${names//$'\n'/ }"
    return 1
  }
}

check_demo_required_labels() {
  local out
  if out="$(namespace_manifest gk-demo-unlabelled | yq 'del(.metadata.labels)' | kubectl create --dry-run=server -f - 2>&1)"; then
    echo "gk-demo-unlabelled was admitted"
    return 1
  fi
  [[ "$(denial_tags <<<"$out")" == ns-must-have-gk ]] ||
    { echo "gk-demo-unlabelled was not denied by ns-must-have-gk: ${out%%$'\n'*}"; return 1; }
  out="$(printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: gk-demo-labelled\n  labels:\n    admission: enabled\n' |
    kubectl create --dry-run=server -f - 2>&1)" || { echo "gk-demo-labelled was rejected: ${out%%$'\n'*}"; return 1; }
}

check_schema_rejects_bad_parameter() {
  local out
  if out="$(yq '.metadata.name = "schema-check" | .spec.parameters.maxHighCVEs = "three"' \
    "$POLICIES_DIR/vulnerability-scan/constraint.yaml" | kubectl create --dry-run=server -f - 2>&1)"; then
    echo "a VulnerabilityScan with maxHighCVEs: \"three\" was accepted"
    return 1
  fi
  [[ "$out" == *maxHighCVEs* ]] || { echo "rejected for another reason: ${out%%$'\n'*}"; return 1; }
}

check_scale_parked() {
  local file="$POLICIES_DIR/require-rollout/examples/allowed-deployment-replicas-zero.yaml" out name
  name="$(yq '.metadata.name' "$file")"
  out="$(NS=guardrails-test-production yq '.metadata.namespace = strenv(NS)' "$file" | kubectl create -f - 2>&1)" ||
    { echo "cannot create the parked Deployment: ${out%%$'\n'*}"; return 1; }
  if out="$(kubectl -n guardrails-test-production scale "deployment/$name" --replicas=3 --dry-run=server 2>&1)"; then
    echo "scaling the parked Deployment to 3 was admitted"
    return 1
  fi
  [[ "$(denial_tags <<<"$out")" == production-requires-argo-rollouts ]] ||
    { echo "not denied by production-requires-argo-rollouts: ${out%%$'\n'*}"; return 1; }
}

check_denial_event() {
  local deadline=$((SECONDS + EVENT_SECONDS))
  while :; do
    if kubectl -n guardrails-test-staging get events --field-selector reason=FailedAdmission -o json 2>/dev/null |
      jq -e --arg c "$ROOT_CONSTRAINT" 'any(.items[]; .message | contains("Constraint: " + $c))' >/dev/null; then
      return 0
    fi
    ((SECONDS < deadline)) || {
      echo "no FailedAdmission Event naming $ROOT_CONSTRAINT in guardrails-test-staging within ${EVENT_SECONDS}s"
      return 1
    }
    sleep "$KUBE_POLL_INTERVAL"
  done
}

check_denial_logged() {
  local logs hits
  # read everything before matching: grep -q in a pipe would end it early, which fails under pipefail
  logs="$(kubectl -n "$GK_NS" logs -l "$GK_WEBHOOK_SELECTOR" --since-time="$START" --tail=-1 2>/dev/null)" || logs=""
  hits="$(grep -F 'denied admission' <<<"$logs" | grep -cF "\"constraint_name\":\"$ROOT_CONSTRAINT\"" || true)"
  ((hits > 0)) ||
    { echo "no 'denied admission' line naming $ROOT_CONSTRAINT in the controller-manager logs since $START"; return 1; }
}

# scope_admits <namespace>: a privileged, unscanned, plain Deployment without commit-sha is admitted
scope_admits() {
  local out
  out="$(cat <<EOF | kubectl apply --dry-run=server -f - 2>&1
apiVersion: apps/v1
kind: Deployment
metadata:
  name: guardrails-scope-check
  namespace: $1
spec:
  replicas: 1
  selector:
    matchLabels:
      app: guardrails-scope-check
  template:
    metadata:
      labels:
        app: guardrails-scope-check
    spec:
      containers:
        - name: app
          image: busybox:1.37
          securityContext:
            privileged: true
EOF
  )" || { echo "denied in $1: ${out%%$'\n'*}"; return 1; }
}

check_scope_system_namespace() {
  scope_admits "$SYSTEM_NAMESPACE"
}

check_scope_config_safety_net() {
  scope_admits oss-platform-guardrails-test
}

# check_audit_clean: wait for an audit of every constraint that started after START, then pass
# only if every totalViolations is 0. A constraint list that cannot be read, or is empty, fails:
# no audit seen is no proof.
check_audit_clean() {
  local deadline=$((SECONDS + AUDIT_SECONDS)) json count stale reason failing
  while :; do
    if json="$(kubectl get constraints -o json 2>/dev/null)" &&
      count="$(jq -e '.items | length' <<<"$json" 2>/dev/null)"; then
      ((count > 0)) || { echo "no constraints exist; run \`just apply-policies\`"; return 1; }
      stale="$(jq -r --arg start "$START" '[.items[] | select((.status.auditTimestamp // "") <= $start) | .metadata.name] | join(", ")' <<<"$json")"
      [[ -n "$stale" ]] || break
      reason="no audit run after $START within ${AUDIT_SECONDS}s for: $stale"
    else
      reason="cannot read the constraints within ${AUDIT_SECONDS}s"
    fi
    ((SECONDS < deadline)) || { echo "$reason"; return 1; }
    sleep "$KUBE_POLL_INTERVAL"
  done
  failing="$(jq -r '[.items[] | select((.status.totalViolations // 0) > 0)
    | "\(.metadata.name) (\(.status.totalViolations))"] | join(", ")' <<<"$json")"
  [[ -n "$failing" ]] || return 0
  # the summary is the row's reason; the listing (capped by constraintViolationsLimit) is detail
  echo "audit violations: $failing"
  jq -r '.items[] | select((.status.totalViolations // 0) > 0) | .metadata.name as $c
    | (.status.violations // [])[] | "\($c): \(.kind) \(.namespace // "")/\(.name): \(.message)"' <<<"$json"
  return 1
}

# --- main --------------------------------------------------------------------------------------

main() {
  local dir file key own id policy out
  require_cmd kubectl jq yq
  mapfile -t DIRS < <(policy_dirs)
  ((${#DIRS[@]} > 0)) || die "no policy folders under $POLICIES_DIR"
  require_cluster
  START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  ROLLOUTS=""
  if kubectl get crd "$ROLLOUT_CRD" >/dev/null 2>&1; then ROLLOUTS=1; fi

  check gatekeeper-ready check_gatekeeper_ready
  check policies-enforced check_policies_enforced
  check webhooks-fail-open check_webhooks_fail_open

  sweep_leftovers
  check scope-env-labels check_scope_env_labels
  check scope-cells-labelled check_scope_cells_labelled
  check scope-ignore-label check_scope_ignore_label

  trap cleanup EXIT
  trap 'cleanup 130' INT
  trap 'cleanup 143' TERM
  create_test_namespaces

  check demo-required-labels check_demo_required_labels
  check schema-rejects-bad-parameter check_schema_rejects_bad_parameter

  for dir in "${DIRS[@]}"; do
    own="$(own_constraint "$dir")"
    policy="${dir##*/}"
    while IFS= read -r file; do
      key="$policy/$(basename "$file" .yaml)"
      out="$(replay "$file" "$own")"
      RESULT[$key]="${out%%$'\n'*}"
      if [[ "$out" == *$'\n'* ]]; then DENIALS[$key]="${out#*$'\n'}"; fi
      report_result "example:$key.yaml" "$key"
    done < <(policy_examples "$dir")
  done
  for key in "${!RESULT[@]}"; do
    id="$(named_check_for "$key")"
    if [[ -n "$id" ]]; then NAMED[$id]=$key; fi
  done
  for id in deny-vulnerable-image-deployment deny-vulnerable-image-rollout deny-missing-commit-sha-deployment \
    deny-missing-commit-sha-rollout deny-unknown-commit-sha deny-root-container-deployment \
    deny-root-container-rollout deny-root-pod deny-plain-deployment-in-production deny-rollout-without-strategy \
    deny-replicaset-in-production deny-bare-pod-in-production deny-cell-label-override \
    allow-replicas-zero-in-production allow-deployment-outside-production; do
    key="${NAMED[$id]:-missing-example-for-$id}"
    report_result "$id" "$key"
    # the evidence of a named denial: Gatekeeper's lines, each tagged [<constraint>], under its row
    if [[ "${RESULT[$key]:-}" == pass && -n "${DENIALS[$key]:-}" ]]; then
      printf '%s\n' "${DENIALS[$key]}" | sed 's/^/    /'
    fi
  done

  check deny-scale-parked-deployment check_scale_parked
  if [[ "${RESULT[$ROOT_EXAMPLE]:-}" == pass ]]; then
    check denial-event check_denial_event
    check denial-logged check_denial_logged
  else
    check denial-event result "$ROOT_EXAMPLE"
    check denial-logged result "$ROOT_EXAMPLE"
  fi
  if kubectl get namespace "$SYSTEM_NAMESPACE" >/dev/null 2>&1; then
    check scope-system-namespace check_scope_system_namespace
  else
    skip_check scope-system-namespace "namespace $SYSTEM_NAMESPACE does not exist"
  fi
  check scope-config-safety-net check_scope_config_safety_net

  trap - EXIT INT TERM
  delete_test_namespaces
  check audit-clean check_audit_clean
  report_exit
}

declare -A NAMED=() DENIALS=()
main
