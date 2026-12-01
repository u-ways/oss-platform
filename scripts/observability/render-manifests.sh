#!/usr/bin/env bash
# Print every object this layer applies outside Helm, as one multi-document YAML stream (design
# D15 step 5 of add-observability): the ClusterRole grafana-dashboard-reader, the NetworkPolicies
# allow-prometheus-api and grafana-ingress, the Argo Rollouts ServiceMonitor and one ConfigMap per
# dashboard in monitoring, labelled grafana_dashboard: "1" with its folder in the grafana_folder
# annotation.
# The scrape-access policy is a template for other layers and is not printed. No cluster call.
#
# Usage: scripts/observability/render-manifests.sh
# Environment: OSS_OBSERVABILITY_ROOT (another tree, for tests)
# Exit codes: 0 printed; 1 a file is missing or yq failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

MANIFESTS=(clusterrole-dashboard-reader.yaml networkpolicy-prometheus-api.yaml networkpolicy-grafana.yaml
  servicemonitor-argo-rollouts.yaml)
# <file under dashboards/> <ConfigMap name> <folder>
DASHBOARDS=(
  "workload-pods.json grafana-dashboard-workload-pods Platform"
  "argo-rollouts.json grafana-dashboard-argo-rollouts Delivery"
)

(($# == 0)) || die "usage: render-manifests.sh"
require_cmd yq
first=1
separator() {
  if [[ -z "$first" ]]; then printf -- '---\n'; fi
  first=""
}
for file in "${MANIFESTS[@]}"; do
  [[ -f "$OBS_DIR/$file" ]] || die "missing $OBS_DIR/$file"
  separator
  yq -N '.' "$OBS_DIR/$file"
done
for entry in "${DASHBOARDS[@]}"; do
  read -r file name folder <<<"$entry"
  [[ -f "$OBS_DIR/dashboards/$file" ]] || die "missing $OBS_DIR/dashboards/$file"
  separator
  FILE="$OBS_DIR/dashboards/$file" KEY="$file" NAME="$name" FOLDER="$folder" NS="$OBS_GRAFANA_NS" yq -n '
    .apiVersion = "v1" | .kind = "ConfigMap" |
    .metadata.name = strenv(NAME) | .metadata.namespace = strenv(NS) |
    .metadata.labels."app.kubernetes.io/managed-by" = "oss-platform" |
    .metadata.labels.grafana_dashboard = "1" |
    .metadata.annotations.grafana_folder = strenv(FOLDER) |
    .data[strenv(KEY)] = load_str(strenv(FILE))'
done
