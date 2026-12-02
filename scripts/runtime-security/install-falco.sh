#!/usr/bin/env bash
# Install or converge Falco and Falcosidekick in falco-system (designs D1, D2, D7, D11 and D12 of
# add-runtime-security). Idempotent: with unchanged inputs the pods are left as they are; a change
# to the platform rules file (the chart's checksum/rules annotation) or to the ruleset or container
# plugin reference (the oss-platform.dev/artifacts annotation) replaces the pods, and the command
# returns only once the new pod has loaded the rules. A pod that was already running before the
# upgrade is never judged by its start-up log, which a long-lived pod may have rotated away: it
# passes when it carries the template's annotations, is Ready, and the cluster's rules ConfigMap
# equals the repository file.
#
# Preflight, before any Kubernetes API or Helm call that could change anything, in this order:
#   1. kernel BTF readable in the k3d server node container (the modern eBPF probe needs it)
#   2. helm reports the pinned HELM_VERSION
#   3. the chart archive is pulled if missing and checked against FALCO_CHART_SHA256
# Then the forwarding mode is settled (mode on stops here, naming the CRD, when a Prometheus
# Operator CRD is missing), the namespace and both NetworkPolicies are applied, and the release is
# upgraded or installed.
#
# Usage: scripts/runtime-security/install-falco.sh [--forwarding auto|on|off]
#   --forwarding  auto (default): forward to the observability stack once its CRDs exist;
#                 on: forward, and fail when a CRD is missing; off: never forward
# Environment: RS_ROLLOUT_TIMEOUT (default 300s), RS_RULES_WAIT (seconds to wait for the rules
#   line in a new pod's log, or for an unchanged pod's checks, default 120)
# Exit codes: 0 installed and ready; 1 a step failed (the message names it); 2 bad usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

ROLLOUT_TIMEOUT="${RS_ROLLOUT_TIMEOUT:-300s}"
RULES_WAIT="${RS_RULES_WAIT:-120}"
RULES_LINE="/etc/falco/rules.d/$RS_RULES_KEY | schema validation: ok"
USAGE="usage: install-falco.sh [--forwarding auto|on|off]"

mode=auto
while (($#)); do
  case "$1" in
    --forwarding)
      (($# >= 2)) || die 2 "$USAGE"
      mode=$2
      shift
      ;;
    --forwarding=*) mode=${1#*=} ;;
    *) die 2 "$USAGE" ;;
  esac
  shift
done
case "$mode" in
  auto | on | off) ;;
  *) die 2 "unknown forwarding mode '$mode'; $USAGE" ;;
esac

# missing_crds: print each forwarding CRD that the cluster does not have
missing_crds() {
  local crd
  for crd in "${RS_FORWARDING_CRDS[@]}"; do
    kubectl get crd "$crd" >/dev/null 2>&1 || printf '%s\n' "$crd"
  done
}

# forwarding_enabled: settle the mode; true when the overlay goes in
forwarding_enabled() {
  local missing=()
  [[ "$mode" != off ]] || { log "    forwarding is off (--forwarding off)"; return 1; }
  mapfile -t missing < <(missing_crds)
  if ((${#missing[@]} == 0)); then
    log "    forwarding is on: ServiceMonitor, PrometheusRule and dashboard for Falcosidekick"
    return 0
  fi
  [[ "$mode" != on ]] ||
    die "forwarding is on, but CRD ${missing[0]} is missing: install the observability stack first (\`just install-observability\`); the release was not changed"
  log "    note: forwarding is off until the observability stack is installed (missing CRD ${missing[0]}); run \`just install-observability\`, then \`just install-falco\` again"
  return 1
}

# pod_uids: the UIDs of the Falco pods that are not being deleted
pod_uids() {
  kubectl -n "$RS_NS" get pods -l "$RS_FALCO_SELECTOR" -o json |
    jq -r '.items[] | select(.metadata.deletionTimestamp == null) | .metadata.uid'
}

# current_pod: "<name> <uid> <ready>" of the Falco pod created from the DaemonSet's current
# template: the same checksum/rules and artefacts annotations
current_pod() {
  local want
  want="$(kubectl -n "$RS_NS" get daemonset "$RS_DAEMONSET" -o json |
    jq -c --arg art "$RS_ARTIFACTS_ANNOTATION" '.spec.template.metadata.annotations // {}
      | {rules: (.["checksum/rules"] // ""), art: (.[$art] // "")}')" || return 1
  [[ "$(jq -r .rules <<<"$want")" != "" ]] || return 1
  kubectl -n "$RS_NS" get pods -l "$RS_FALCO_SELECTOR" -o json |
    jq -r --argjson want "$want" --arg art "$RS_ARTIFACTS_ANNOTATION" '[.items[]
      | select(.metadata.deletionTimestamp == null)
      | select((.metadata.annotations["checksum/rules"] // "") == $want.rules
          and (.metadata.annotations[$art] // "") == $want.art)
      | [.metadata.name, .metadata.uid,
         ([.status.conditions[]? | select(.type == "Ready") | .status] | first // "False")]
      | join(" ")] | first // empty'
}

# rules_configmap_current: true when the cluster's rules ConfigMap holds the repository's file
rules_configmap_current() {
  local held
  held="$(kubectl -n "$RS_NS" get configmap "$RS_RULES_CONFIGMAP" -o json |
    jq -r --arg key "$RS_RULES_KEY" '.data[$key] // empty')" || return 1
  [[ -n "$held" && "$held" == "$(cat "$RS_RULES_FILE")" ]]
}

# wait_rules_loaded <uid…>: wait until the current-template pod has loaded the platform rules.
# A pod whose UID was there before the upgrade is unchanged: it passes when it is Ready and the
# rules ConfigMap equals the repository file, without reading its log. A new pod passes once its
# log shows the rules line. The log is read whole into a variable and matched there, never piped
# into an early-exiting grep, which under pipefail would fail on a long log (SIGPIPE).
wait_rules_loaded() {
  local deadline=$((SECONDS + RULES_WAIT)) pod="" uid="" ready="" text="" reason="" before=" $* "
  while :; do
    pod="" uid="" ready=""
    read -r pod uid ready < <(current_pod 2>/dev/null || true) || true
    if [[ -z "$pod" ]]; then
      reason="no Falco pod carries the DaemonSet template's annotations"
    elif [[ "$before" == *" $uid "* ]]; then
      if [[ "$ready" != True ]]; then
        reason="the unchanged pod $pod is not Ready"
      elif ! rules_configmap_current; then
        reason="$RS_RULES_KEY in ConfigMap $RS_NS/$RS_RULES_CONFIGMAP differs from $RS_RULES_FILE"
      else
        log "    $pod: unchanged (template annotations, Ready, and the rules ConfigMap equals the repository file)"
        return 0
      fi
    else
      text="$(kubectl -n "$RS_NS" logs "$pod" -c falco 2>/dev/null)" || text=""
      if grep -qF -- "$RULES_LINE" <<<"$text"; then
        log "    $pod: $RULES_LINE"
        return 0
      fi
      reason="the new Falco pod $pod did not log '$RULES_LINE'"
    fi
    ((SECONDS < deadline)) ||
      die "$reason within ${RULES_WAIT}s; see \`kubectl -n $RS_NS logs ds/$RS_DAEMONSET -c falco\`"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

main() {
  local archive forwarding="" args=() before=() policy uids
  load_versions HELM_VERSION "${RS_KEYS[@]}"
  require_cmd docker helm kubectl jq sha256sum

  log "==> preflight"
  rs_check_btf
  rs_check_helm
  archive="$(rs_chart_archive)"
  log "    kernel BTF, helm ${HELM_VERSION#v} and chart falco $FALCO_CHART_VERSION (sha256 verified)"
  require_cluster

  log "==> forwarding ($mode)"
  if forwarding_enabled; then forwarding=1; fi

  log "==> namespace and NetworkPolicies"
  kubectl apply -f "$RS_DIR/namespace.yaml" >/dev/null || die "cannot apply $RS_DIR/namespace.yaml"
  for policy in networkpolicy-falco.yaml networkpolicy-falcosidekick.yaml; do
    kubectl apply -f "$RS_DIR/$policy" >/dev/null || die "cannot apply $RS_DIR/$policy"
  done
  uids="$(pod_uids)" || die "cannot list the Falco pods in $RS_NS"
  if [[ -n "$uids" ]]; then mapfile -t before <<<"$uids"; fi

  log "==> release $RS_RELEASE (chart $FALCO_CHART_VERSION, Falco $FALCO_VERSION)"
  rs_helm_args
  args=(upgrade --install "$RS_RELEASE" "$archive" --namespace "$RS_NS" --values "$RS_VALUES")
  if [[ -n "$forwarding" ]]; then
    args+=(--values "$RS_FORWARDING_VALUES")
  fi
  helm "${args[@]}" "${RS_HELM_ARGS[@]}" >/dev/null || die "helm upgrade of release $RS_RELEASE failed"
  kubectl -n "$RS_NS" rollout status "daemonset/$RS_DAEMONSET" --timeout="$ROLLOUT_TIMEOUT" >/dev/null ||
    die "daemonset $RS_NS/$RS_DAEMONSET did not become ready within $ROLLOUT_TIMEOUT"
  kubectl -n "$RS_NS" rollout status "deployment/$RS_SIDEKICK" --timeout="$ROLLOUT_TIMEOUT" >/dev/null ||
    die "deployment $RS_NS/$RS_SIDEKICK did not become ready within $ROLLOUT_TIMEOUT"

  log "==> rules"
  wait_rules_loaded "${before[@]}"
  log "Falco $FALCO_VERSION is ready in $RS_NS; check it with \`just verify-runtime-security\`"
}

main
