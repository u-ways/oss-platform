#!/usr/bin/env bash
# Install or converge the observability layer (design D3 to D6 and D15 of add-observability):
# OpenChoreo's metrics module as the platform's only Prometheus, the layer's own objects, and
# Grafana in monitoring. Both chart archives are verified before any cluster call. It returns
# only when the monitoring.coreos.com CRDs are established, both operator StatefulSets have
# rolled out with bound volumes, the metrics adapter is available and Grafana reports healthy.
#
# This layer owns the module release: an existing release (for example one made by OpenChoreo's
# upstream k3d script) is upgraded in place to this layer's values, never duplicated. Running it
# again changes no long-running workload and keeps the Grafana admin Secret.
#
# Usage: scripts/observability/install-observability.sh
# Environment: OBS_POLL_SECONDS (one deadline for the reconcile and StatefulSet waits, default 300),
#   OBS_PVC_SECONDS (default 120), OBS_HEALTH_SECONDS (Grafana health, default 120); tests
#   shorten them
# Exit codes: 0 installed and healthy; 1 a step failed (the message names it).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

ROLLOUT_TIMEOUT=5m
POLL_SECONDS="${OBS_POLL_SECONDS:-300}"
PVC_SECONDS="${OBS_PVC_SECONDS:-120}"
HEALTH_SECONDS="${OBS_HEALTH_SECONDS:-120}"
KEYS=(OBSERVABILITY_METRICS_CHART OBSERVABILITY_METRICS_VERSION OBSERVABILITY_METRICS_CHART_SHA256
  GRAFANA_CHART GRAFANA_CHART_VERSION GRAFANA_CHART_SHA256 GRAFANA_VERSION GRAFANA_IMAGE_DIGEST
  GRAFANA_SIDECAR_VERSION GRAFANA_SIDECAR_IMAGE_DIGEST)

(($# == 0)) || die "usage: install-observability.sh"

# rollout <kind/name> <namespace>: wait for a rollout, naming it on failure
rollout() {
  kubectl -n "$2" rollout status "$1" --timeout="$ROLLOUT_TIMEOUT" >/dev/null ||
    die "$2/$1 did not roll out within $ROLLOUT_TIMEOUT"
}

wait_crds() {
  local crds=()
  mapfile -t crds < <(kubectl get crd -o name | grep '\.monitoring\.coreos\.com$' || true)
  ((${#crds[@]} > 0)) || die "no monitoring.coreos.com CRD exists after the module install"
  kubectl wait --for=condition=Established --timeout="$ROLLOUT_TIMEOUT" "${crds[@]}" >/dev/null ||
    die "the monitoring.coreos.com CRDs were not established within $ROLLOUT_TIMEOUT"
}

# wait_statefulset <name> <deadline>: the operator creates it after Helm returns, so poll for it
# first, until the deadline the reconcile waits share
wait_statefulset() {
  local name=$1 deadline=$2
  until kubectl -n "$OBS_NS" get statefulset "$name" >/dev/null 2>&1; do
    ((SECONDS < deadline)) ||
      die "statefulset/$name did not appear in $OBS_NS within ${POLL_SECONDS}s (the Prometheus Operator creates it)"
    sleep "$KUBE_POLL_INTERVAL"
  done
  rollout "statefulset/$name" "$OBS_NS"
}

# wait_reconciled <kind> <statefulset> <deadline>: poll until the operator reports Reconciled for
# the current generation. It sets that only once its sync has created the StatefulSet, so a
# timeout names the StatefulSet: missing, or there but not reconciled.
wait_reconciled() {
  local kind=$1 sts=$2 deadline=$3 state=""
  while :; do
    state="$(kubectl -n "$OBS_NS" get "$kind" "$OBS_PROMETHEUS_NAME" -o json 2>/dev/null | jq -r '
      .metadata.generation as $g | [.status.conditions[]? | select(.type == "Reconciled")][0] as $c
      | if $c.status == "True" and $c.observedGeneration == $g then "yes" else "no" end' 2>/dev/null)" || state=""
    [[ "$state" != yes ]] || return 0
    if ((SECONDS >= deadline)); then
      kubectl -n "$OBS_NS" get statefulset "$sts" >/dev/null 2>&1 ||
        die "statefulset/$sts did not appear in $OBS_NS within ${POLL_SECONDS}s (the Prometheus Operator creates it; $kind/$OBS_PROMETHEUS_NAME is not reconciled)"
      die "the Prometheus Operator did not reconcile $kind/$OBS_PROMETHEUS_NAME within ${POLL_SECONDS}s (statefulset/$sts not reconciled)"
    fi
    sleep "$KUBE_POLL_INTERVAL"
  done
}

wait_pvc_bound() {
  local name=$1 deadline=$((SECONDS + PVC_SECONDS)) phase
  while :; do
    phase="$(kubectl -n "$OBS_NS" get pvc "$name" -o 'jsonpath={.status.phase}' 2>/dev/null)" || phase=""
    [[ "$phase" != Bound ]] || return 0
    ((SECONDS < deadline)) || die "PersistentVolumeClaim $OBS_NS/$name is '${phase:-missing}', not Bound, after ${PVC_SECONDS}s"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

wait_grafana_health() {
  local deadline=$((SECONDS + HEALTH_SECONDS)) out=""
  while :; do
    out="$(kubectl get --raw "$OBS_GRAFANA_PROXY/api/health" 2>/dev/null)" || out=""
    [[ "$(jq -r '.database // empty' <<<"$out" 2>/dev/null)" != ok ]] || return 0
    ((SECONDS < deadline)) || die "Grafana did not report a healthy database within ${HEALTH_SECONDS}s"
    sleep "$KUBE_POLL_INTERVAL"
  done
}

main() {
  local module_archive grafana_archive sts deadline
  load_versions "${KEYS[@]}"
  require_cmd helm kubectl jq yq sha256sum
  log "==> charts"
  module_archive="$(obs_fetch_chart module)"
  grafana_archive="$(obs_fetch_chart grafana)"
  obs_module_args
  obs_grafana_args
  require_cluster

  log "==> namespaces and the Grafana admin Secret"
  ensure_namespace "$OBS_NS"
  ensure_namespace "$OBS_GRAFANA_NS"
  ensure_secret "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET" admin-user=admin admin-password=@random >&2

  log "==> release $OBS_MODULE_RELEASE (chart $OBSERVABILITY_METRICS_VERSION) in $OBS_NS"
  helm upgrade --install "$OBS_MODULE_RELEASE" "$module_archive" "${OBS_MODULE_ARGS[@]}" --timeout 10m >/dev/null ||
    die "helm upgrade of release $OBS_MODULE_RELEASE failed"
  wait_crds
  for sts in "${OBS_MODULE_DEPLOYMENTS[@]}"; do
    rollout "deployment/$sts" "$OBS_NS"
  done
  # The operator applies a changed Prometheus or Alertmanager spec after Helm returns; wait until
  # it has reconciled both resources, so the rollout waits below see the new StatefulSets. The
  # reconcile and appearance waits share one deadline (OBS_POLL_SECONDS, 5 minutes).
  deadline=$((SECONDS + POLL_SECONDS))
  wait_reconciled prometheus "${OBS_STATEFULSETS[0]}" "$deadline"
  wait_reconciled alertmanager "${OBS_STATEFULSETS[1]}" "$deadline"
  for sts in "${OBS_STATEFULSETS[@]}"; do
    wait_statefulset "$sts" "$deadline"
  done
  for sts in "${OBS_STATEFULSETS[@]}"; do
    wait_pvc_bound "$sts-db-$sts-0"
  done
  rollout "deployment/$OBS_ADAPTER" "$OBS_NS"

  log "==> manifests (dashboard reader role, Prometheus and Grafana policies, Argo Rollouts monitor, dashboards)"
  "$ROOT/scripts/observability/render-manifests.sh" |
    kubectl apply --server-side --field-manager=oss-platform -f - >/dev/null ||
    die "cannot apply the layer's manifests"

  log "==> release $OBS_GRAFANA_RELEASE (chart $GRAFANA_CHART_VERSION, Grafana $GRAFANA_VERSION) in $OBS_GRAFANA_NS"
  helm upgrade --install "$OBS_GRAFANA_RELEASE" "$grafana_archive" "${OBS_GRAFANA_ARGS[@]}" --timeout 10m >/dev/null ||
    die "helm upgrade of release $OBS_GRAFANA_RELEASE failed"
  rollout deployment/grafana "$OBS_GRAFANA_NS"
  wait_grafana_health

  log "the observability layer is ready. Open Grafana with \`just open-grafana\` at http://localhost:$(obs_registry workstation)"
  log "and sign in as admin with the password from \`just show-grafana-password\`; check it with \`just verify-observability\`"
}

main
