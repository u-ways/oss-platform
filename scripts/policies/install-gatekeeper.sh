#!/usr/bin/env bash
# Install or converge OPA Gatekeeper (design D1, D9 and D10 of add-policy-guardrails): the
# upstream chart archive, verified by SHA-256 before any cluster call, with every image pinned by
# tag@digest from versions.env, two webhook replicas, one audit pod and fail-open webhooks. It
# returns only once the webhook has two ready endpoints, so the next layer's objects are
# evaluated rather than let through by the open failure policy.
#
# A release whose latest revision is failed is upgraded. One left pending by an interrupted run
# is recovered first (Helm refuses to upgrade it): rolled back to its last deployed revision, or
# uninstalled when a first install never completed.
#
# Usage: scripts/policies/install-gatekeeper.sh [--force-upgrade]
#   --force-upgrade  run helm upgrade even when the release is deployed with the same chart
#                    and values (otherwise Helm is skipped and no revision is created)
# Exit codes: 0 installed and checked; 1 a step failed (the message names it).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/policies/lib.sh
source "$ROOT/scripts/policies/lib.sh"

ROLLOUT_TIMEOUT=300s
ENDPOINT_SECONDS="${GK_ENDPOINT_SECONDS:-120}"
WEBHOOK_CONFIG=gatekeeper-validating-webhook-configuration
WEBHOOKS=(validation.gatekeeper.sh check-ignore-label.gatekeeper.sh)
DEPLOYMENTS=(gatekeeper-controller-manager gatekeeper-audit)
IGNORE_LABEL=admission.gatekeeper.sh/ignore

force=""
while (($#)); do
  case "$1" in
    --force-upgrade) force=1 ;;
    *) die "usage: install-gatekeeper.sh [--force-upgrade]" ;;
  esac
  shift
done

# release_current: true when the release is deployed with the pinned chart and our values
release_current() {
  local meta status chart_version values
  meta="$(helm get metadata "$GK_RELEASE" --namespace "$GK_NS" -o json 2>/dev/null)" || return 1
  status="$(jq -r '.status // ""' <<<"$meta")"
  chart_version="$(jq -r '.version // ""' <<<"$meta")"
  if [[ "$status" != deployed ]]; then
    log "    release $GK_RELEASE is '$status', so it is upgraded"
    return 1
  fi
  if [[ "${chart_version#v}" != "${GATEKEEPER_VERSION#v}" ]]; then
    log "    release $GK_RELEASE runs chart $chart_version, not ${GATEKEEPER_VERSION#v}"
    return 1
  fi
  values="$(helm get values "$GK_RELEASE" --namespace "$GK_NS" -o json | jq -cS .)" || return 1
  if [[ "$values" != "$(gk_expected_values)" ]]; then
    log "    the values of release $GK_RELEASE differ from $GK_DIR/values.yaml and the pins"
    return 1
  fi
}

# recover_pending: Helm refuses to upgrade a release whose latest revision is pending ("another
# operation (install/upgrade/rollback) is in progress"). Server recipes hold the server lock, so a
# pending revision can only be left by an interrupted run: roll back to the last deployed
# revision, or uninstall a first install that never completed. The CRDs stay either way (the chart
# ships them in crds/, which Helm never deletes), and with them the templates and constraints.
recover_pending() {
  local status revision
  status="$(helm get metadata "$GK_RELEASE" --namespace "$GK_NS" -o json 2>/dev/null | jq -r '.status // ""')" ||
    status=""
  [[ "$status" == pending-* ]] || return 0
  revision="$(helm history "$GK_RELEASE" --namespace "$GK_NS" -o json | jq -r '
    ([.[] | select(.status == "deployed") | .revision] | max)
    // ([.[] | select(.status == "superseded") | .revision] | max) // empty')" ||
    die "release $GK_RELEASE is '$status', and its history cannot be read"
  if [[ -n "$revision" ]]; then
    log "    release $GK_RELEASE is '$status' (an interrupted run); rolling back to revision $revision"
    helm rollback "$GK_RELEASE" "$revision" --namespace "$GK_NS" >/dev/null ||
      die "release $GK_RELEASE is '$status' and the rollback to revision $revision failed; run \`helm rollback $GK_RELEASE $revision -n $GK_NS\`, then this recipe again"
  else
    log "    release $GK_RELEASE is '$status' with no deployed revision (an interrupted first install); uninstalling it"
    helm uninstall "$GK_RELEASE" --namespace "$GK_NS" >/dev/null ||
      die "release $GK_RELEASE is '$status' and the uninstall failed; run \`helm uninstall $GK_RELEASE -n $GK_NS\`, then this recipe again"
  fi
}

upgrade() {
  local archive=$1 args=() pair
  args=(upgrade --install "$GK_RELEASE" "$archive" --namespace "$GK_NS" --create-namespace
    --values "$GK_DIR/values.yaml")
  while IFS= read -r pair; do
    args+=(--set-string "$pair")
  done < <(gk_image_args)
  log "    helm upgrade --install $GK_RELEASE (chart ${GATEKEEPER_VERSION#v}) in $GK_NS"
  helm "${args[@]}" >/dev/null || die "helm upgrade of release $GK_RELEASE failed"
}

wait_endpoints() {
  local deadline=$((SECONDS + ENDPOINT_SECONDS)) ready=0
  while :; do
    ready="$(kubectl -n "$GK_NS" get endpointslices -l kubernetes.io/service-name=gatekeeper-webhook-service -o json 2>/dev/null |
      jq '[.items[].endpoints[]? | select(.conditions.ready == true)] | length' 2>/dev/null)" || ready=0
    [[ "$ready" =~ ^[0-9]+$ ]] || ready=0
    ((ready < 2)) || return 0
    ((SECONDS < deadline)) ||
      die "Service $GK_NS/gatekeeper-webhook-service has $ready ready endpoints, not 2, after ${ENDPOINT_SECONDS}s"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

# assert_fail_open: both validating webhooks Ignore with 3 s, and no mutating webhook
assert_fail_open() {
  local json name policy timeout mutating
  json="$(kubectl get validatingwebhookconfiguration "$WEBHOOK_CONFIG" -o json)" ||
    die "ValidatingWebhookConfiguration $WEBHOOK_CONFIG not found"
  for name in "${WEBHOOKS[@]}"; do
    policy="$(NAME="$name" jq -r '.webhooks[] | select(.name == env.NAME) | .failurePolicy' <<<"$json")"
    timeout="$(NAME="$name" jq -r '.webhooks[] | select(.name == env.NAME) | .timeoutSeconds' <<<"$json")"
    [[ "$policy" == Ignore && "$timeout" == 3 ]] ||
      die "webhook $name has failurePolicy '${policy:-missing}' and timeoutSeconds '${timeout:-missing}', not Ignore and 3"
  done
  mutating="$(kubectl get mutatingwebhookconfigurations -l gatekeeper.sh/system=yes -o name)" ||
    die "cannot list MutatingWebhookConfigurations"
  [[ -z "$mutating" ]] || die "a Gatekeeper mutating webhook is installed: ${mutating//$'\n'/ }"
}

main() {
  local archive deployment
  load_versions GATEKEEPER_VERSION GATEKEEPER_CHART_REPO GATEKEEPER_CHART_SHA256 \
    GATEKEEPER_IMAGE_DIGEST GATEKEEPER_CRDS_IMAGE_DIGEST GATEKEEPER_PROBE_IMAGE_VERSION \
    GATEKEEPER_PROBE_IMAGE_DIGEST
  require_cmd helm kubectl jq yq sha256sum
  log "==> chart gatekeeper ${GATEKEEPER_VERSION#v}"
  archive="$(gk_chart_archive)"
  require_cluster

  log "==> release"
  recover_pending
  if [[ -z "$force" ]] && release_current; then
    log "    release $GK_RELEASE is deployed with the pinned chart and values; helm skipped"
  else
    upgrade "$archive"
  fi
  for deployment in "${DEPLOYMENTS[@]}"; do
    kubectl -n "$GK_NS" rollout status "deployment/$deployment" --timeout="$ROLLOUT_TIMEOUT" >/dev/null ||
      die "deployment $GK_NS/$deployment did not become ready within $ROLLOUT_TIMEOUT"
  done

  log "==> webhook endpoints"
  wait_endpoints

  log "==> namespace label, Config and webhooks"
  kubectl label namespace "$GK_NS" "$IGNORE_LABEL=no-self-managing" --overwrite >/dev/null ||
    die "cannot label namespace $GK_NS with $IGNORE_LABEL"
  kubectl apply --server-side --field-manager="$GK_FIELD_MANAGER" -f "$GK_DIR/config.yaml" >/dev/null ||
    die "cannot apply the Gatekeeper Config $GK_DIR/config.yaml"
  assert_fail_open
  log "Gatekeeper ${GATEKEEPER_VERSION#v} is ready in $GK_NS; apply the policies with \`just apply-policies\`"
}

main
