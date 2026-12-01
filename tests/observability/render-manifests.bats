#!/usr/bin/env bats
# Tests for scripts/observability/render-manifests.sh: the objects it prints, their labels, and the
# dashboards carried byte for byte.

load ../helpers
load fixture

setup() {
  obs_setup
}

@test "it prints the role, the policies, the monitor and one ConfigMap per dashboard, and no scrape template" {
  run "$REPO_ROOT/scripts/observability/render-manifests.sh"
  [ "$status" -eq 0 ]
  kinds="$(yq -N '.kind + "/" + (.metadata.namespace // "-") + "/" + .metadata.name' <<<"$output" | tr '\n' ' ')"
  [ "$kinds" = "ClusterRole/-/grafana-dashboard-reader NetworkPolicy/openchoreo-observability-plane/allow-prometheus-api NetworkPolicy/monitoring/grafana-ingress ServiceMonitor/monitoring/argo-rollouts ConfigMap/monitoring/grafana-dashboard-workload-pods ConfigMap/monitoring/grafana-dashboard-argo-rollouts " ]
  [[ "$output" != *allow-prometheus-scrape* ]]
  [ "$(yq -N '.metadata.labels."app.kubernetes.io/managed-by"' <<<"$output" | sort -u)" = oss-platform ]
}

@test "dashboard ConfigMaps carry the loader label, the folder and the file unchanged" {
  run "$REPO_ROOT/scripts/observability/render-manifests.sh"
  [ "$status" -eq 0 ]
  argo="$(yq -o=json 'select(.metadata.name == "grafana-dashboard-argo-rollouts")' <<<"$output")"
  [ "$(jq -r '.metadata.labels.grafana_dashboard' <<<"$argo")" = 1 ]
  [ "$(jq -r '.metadata.annotations.grafana_folder' <<<"$argo")" = Delivery ]
  [ "$(jq -j '.data["argo-rollouts.json"]' <<<"$argo" | sha256sum | cut -d' ' -f1)" = \
    "$(sha256sum "$REPO_ROOT/platform/observability/dashboards/argo-rollouts.json" | cut -d' ' -f1)" ]
  [ "$(yq -r 'select(.metadata.name == "grafana-dashboard-workload-pods") | .metadata.annotations.grafana_folder' <<<"$output")" = Platform ]
}

@test "a missing manifest is named" {
  tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/platform"
  cp -R "$REPO_ROOT/platform/observability" "$tree/platform/"
  rm "$tree/platform/observability/servicemonitor-argo-rollouts.yaml"
  OSS_OBSERVABILITY_ROOT="$tree" run "$REPO_ROOT/scripts/observability/render-manifests.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing $tree/platform/observability/servicemonitor-argo-rollouts.yaml"* ]]
}
