#!/usr/bin/env bash
# Apply the policies to the cluster in order (design D9 of add-policy-guardrails):
#   1. every ConstraintTemplate, then wait until every running webhook pod reports it at its
#      current generation without errors and its constraint CRD is Established (created alone
#      is not enough: the audit pod may report first, and a webhook pod that has not loaded the
#      template rejects its constraint);
#   2. every Constraint, retried with backoff while Gatekeeper does not know its template yet,
#      then wait until every Gatekeeper pod reports it enforced;
#   3. delete templates this layer applied earlier that no longer exist in policies/.
# Every write is a server-side apply with the field manager policy-guardrails and never forces
# conflicts, so data keys another field manager recorded live are kept, and a key both set to
# different values fails the run. Templates and constraints get the layer's labels here.
#
# Usage: scripts/policies/apply-policies.sh
# Environment: GK_TEMPLATE_SECONDS (90), GK_ENFORCE_SECONDS (120), GK_RETRY_DELAYS ("2 4 8 16"),
#   OSS_POLICIES_DIR (tests)
# Exit codes: 0 every policy applied and enforced; 1 a step failed (the message names it).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/policies/lib.sh
source "$ROOT/scripts/policies/lib.sh"

TEMPLATE_SECONDS="${GK_TEMPLATE_SECONDS:-90}"
ENFORCE_SECONDS="${GK_ENFORCE_SECONDS:-120}"
read -ra RETRY_DELAYS <<<"${GK_RETRY_DELAYS:-2 4 8 16}"
# Errors that mean Gatekeeper or the API server does not know the template yet
RETRYABLE='no matches for kind|ensure CRDs are installed|could not find the requested resource|template .*not found|not found.*template|code 422|StatusCode: 422|Unprocessable'

(($# == 0)) || die "usage: apply-policies.sh"

# labelled <file>: the file's object with the layer's labels added
labelled() {
  local expr=". " label
  for label in "${GK_LABELS[@]}"; do
    expr+=" | .metadata.labels[\"${label%%=*}\"] = \"${label#*=}\""
  done
  yq "$expr" "$1"
}

# ssa <file>: server-side apply of the labelled object; prints kubectl's error output on failure
ssa() {
  { labelled "$1" | kubectl apply --server-side --field-manager="$GK_FIELD_MANAGER" -f - >/dev/null; } 2>&1
}

# wait_until <seconds> <what> <state command…>: poll until the command prints "ready"; die on
# "errors: …" at once, and on a timeout with the last state
wait_until() {
  local seconds=$1 what=$2 deadline state
  shift 2
  deadline=$((SECONDS + seconds))
  while :; do
    state="$("$@")"
    case "$state" in
      ready) return 0 ;;
      errors:*) die "$what failed in Gatekeeper: ${state#errors: }" ;;
    esac
    ((SECONDS < deadline)) || die "timed out after ${seconds}s waiting for $what (${state#waiting: })"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

apply_templates() {
  local dir file name out
  for dir in "${DIRS[@]}"; do
    file="$dir/template.yaml"
    name="$(yq '.metadata.name' "$file")"
    log "    template $name"
    out="$(ssa "$file")" || die "cannot apply ConstraintTemplate $name: ${out%%$'\n'*}"
  done
  for dir in "${DIRS[@]}"; do
    name="$(yq '.metadata.name' "$dir/template.yaml")"
    wait_until "$TEMPLATE_SECONDS" "ConstraintTemplate $name" template_state "$name"
    kubectl wait --for=condition=Established "crd/$name.constraints.gatekeeper.sh" --timeout=60s >/dev/null ||
      die "the CRD $name.constraints.gatekeeper.sh did not become Established within 60s"
  done
}

apply_constraints() {
  local dir file kind name out attempt delay
  for dir in "${DIRS[@]}"; do
    file="$dir/constraint.yaml"
    kind="$(yq '.kind' "$file")"
    name="$(yq '.metadata.name' "$file")"
    log "    constraint $name"
    attempt=1
    until out="$(ssa "$file")"; do
      if [[ ! "$out" =~ $RETRYABLE ]]; then
        die "cannot apply $kind $name: ${out%%$'\n'*}"
      fi
      if ((attempt > ${#RETRY_DELAYS[@]})); then
        die "cannot apply $kind $name after $attempt attempts, Gatekeeper still does not know its template: ${out%%$'\n'*}"
      fi
      delay=${RETRY_DELAYS[$((attempt - 1))]}
      log "    $kind $name: template not known yet, retrying in ${delay}s"
      sleep "$delay"
      attempt=$((attempt + 1))
    done
  done
  for dir in "${DIRS[@]}"; do
    kind="$(yq '.kind' "$dir/constraint.yaml")"
    name="$(yq '.metadata.name' "$dir/constraint.yaml")"
    wait_until "$ENFORCE_SECONDS" "$kind $name to be enforced" constraint_state "$kind" "$name"
  done
}

prune() {
  local name wanted=" " dir
  for dir in "${DIRS[@]}"; do
    wanted+="$(yq '.metadata.name' "$dir/template.yaml") "
  done
  while IFS= read -r name; do
    name="${name#*/}"
    [[ -n "$name" && "$wanted" != *" $name "* ]] || continue
    log "    delete ConstraintTemplate $name (no longer in policies/)"
    kubectl delete constrainttemplate "$name" --wait=true --timeout=60s >/dev/null ||
      die "cannot delete ConstraintTemplate $name"
  done < <(kubectl get constrainttemplates -l "${GK_LABELS[1]}" -o name)
}

summary() {
  local dir template kind name action tgen cgen pods enforced
  printf '%-20s %-24s %-36s %-7s %-9s %s\n' POLICY TEMPLATE CONSTRAINT ACTION ENFORCED GENERATION
  for dir in "${DIRS[@]}"; do
    template="$(yq '.metadata.name' "$dir/template.yaml")"
    kind="$(yq '.kind' "$dir/constraint.yaml")"
    name="$(yq '.metadata.name' "$dir/constraint.yaml")"
    tgen="$(kubectl get constrainttemplate "$template" -o 'jsonpath={.metadata.generation}')"
    read -r action cgen pods enforced < <(kubectl get "${kind,,}.constraints.gatekeeper.sh" "$name" -o json |
      jq -r '[(.spec.enforcementAction // "deny"), .metadata.generation, (.status.byPod // [] | length),
        ([.status.byPod[]? | select(.enforced == true)] | length)] | @tsv')
    printf '%-20s %-24s %-36s %-7s %-9s %s\n' "${dir##*/}" "$template" "$name" "$action" "$enforced/$pods" "$tgen/$cgen"
  done
}

main() {
  require_cmd kubectl jq yq
  mapfile -t DIRS < <(policy_dirs)
  ((${#DIRS[@]} > 0)) || die "no policy folders under $POLICIES_DIR"
  require_cluster
  kubectl -n "$GK_NS" get deployment gatekeeper-controller-manager >/dev/null 2>&1 ||
    die "Gatekeeper is not installed in $GK_NS; run \`just install-gatekeeper\` first"
  log "==> templates"
  apply_templates
  log "==> constraints"
  apply_constraints
  log "==> prune"
  prune
  summary
}

main
