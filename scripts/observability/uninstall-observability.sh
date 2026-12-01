#!/usr/bin/env bash
# Remove the observability layer (design D15 of add-observability), in the reverse order of the
# install: the Grafana release, the layer's manifests, the metrics module release, then the
# monitoring namespace (and with it the Grafana admin Secret).
#
# It keeps the monitoring.coreos.com CRDs (Helm never deletes a chart's crds/) and the Prometheus
# and Alertmanager PersistentVolumeClaims (the StatefulSets' default retention is Retain), so a
# reinstall reuses the data. --purge-data deletes those claims too, and with them the data (the
# local-path StorageClass reclaims with Delete).
#
# OpenChoreo's observability plane reads metrics through this Prometheus, so the script refuses
# while a ClusterObservabilityPlane exists unless --force says the portal's metrics views may go
# empty. add-openchoreo-core always creates one, so a normal uninstall needs --force.
#
# Usage: scripts/observability/uninstall-observability.sh [--force] [--purge-data]
# Exit codes: 0 removed; 1 refused or a step failed; 2 bad usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

force="" purge=""
while (($#)); do
  case "$1" in
    --force) force=1 ;;
    --purge-data) purge=1 ;;
    *)
      printf 'usage: uninstall-observability.sh [--force] [--purge-data]\n' >&2
      exit 2
      ;;
  esac
  shift
done

require_cmd helm kubectl yq
require_cluster

planes="$(kubectl get clusterobservabilityplanes.openchoreo.dev -o name 2>/dev/null || true)"
if [[ -n "$planes" && -z "$force" ]]; then
  die "OpenChoreo's observability plane (${planes//$'\n'/ }) reads metrics through this Prometheus; its metrics views go empty without it. Run \`just uninstall-observability --force\` to remove it anyway"
fi

log "==> release $OBS_GRAFANA_RELEASE in $OBS_GRAFANA_NS"
helm uninstall "$OBS_GRAFANA_RELEASE" --namespace "$OBS_GRAFANA_NS" --ignore-not-found --wait --timeout 5m >/dev/null ||
  die "cannot uninstall release $OBS_GRAFANA_RELEASE"

log "==> manifests"
"$ROOT/scripts/observability/render-manifests.sh" |
  kubectl delete --ignore-not-found --wait=true --timeout=120s -f - >/dev/null ||
  die "cannot delete the layer's manifests"

log "==> release $OBS_MODULE_RELEASE in $OBS_NS"
helm uninstall "$OBS_MODULE_RELEASE" --namespace "$OBS_NS" --ignore-not-found --wait --timeout 5m >/dev/null ||
  die "cannot uninstall release $OBS_MODULE_RELEASE"
# The operator's objects go with their owner resources; wait until the pods are gone.
kubectl -n "$OBS_NS" wait --for=delete pod \
  -l "app.kubernetes.io/managed-by=prometheus-operator,app.kubernetes.io/instance=$OBS_PROMETHEUS_NAME" \
  --timeout=180s >/dev/null 2>&1 || true

log "==> namespace $OBS_GRAFANA_NS"
kubectl delete namespace "$OBS_GRAFANA_NS" --ignore-not-found --wait=true --timeout=180s >/dev/null ||
  die "cannot delete namespace $OBS_GRAFANA_NS"

claims=()
for sts in "${OBS_STATEFULSETS[@]}"; do
  claims+=("$sts-db-$sts-0")
done
if [[ -n "$purge" ]]; then
  log "==> claims (--purge-data): ${claims[*]}"
  kubectl -n "$OBS_NS" delete pvc "${claims[@]}" --ignore-not-found --wait=true --timeout=120s >/dev/null ||
    die "cannot delete the claims ${claims[*]}"
  log "removed the observability layer and its data; the monitoring.coreos.com CRDs stay"
else
  log "removed the observability layer; kept the claims ${claims[*]} and the monitoring.coreos.com CRDs (a reinstall reuses them)"
fi
