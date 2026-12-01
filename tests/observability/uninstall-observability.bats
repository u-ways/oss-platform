#!/usr/bin/env bats
# Tests for scripts/observability/uninstall-observability.sh against fake helm and kubectl: the
# refusal while OpenChoreo's observability plane uses the metrics, the reverse order, and the
# claims kept unless --purge-data.

load ../helpers
load fixture

setup() {
  obs_setup
  fake_cluster
}

uninstall() {
  run "$REPO_ROOT/scripts/observability/uninstall-observability.sh" "$@"
}

@test "it refuses while a ClusterObservabilityPlane exists, unless --force" {
  FAKE_PLANE=1 uninstall
  [ "$status" -eq 1 ]
  [[ "$output" == *"just uninstall-observability --force"* ]]
  refute grep -q '^helm uninstall' "$CALLS"
  FAKE_PLANE=1 uninstall --force
  [ "$status" -eq 0 ]
  grep -q '^helm uninstall grafana' "$CALLS"
}

@test "it removes Grafana, the manifests, the module and monitoring in that order, and keeps the claims" {
  uninstall
  [ "$status" -eq 0 ]
  g="$(grep -n '^helm uninstall grafana --namespace monitoring' "$CALLS" | cut -d: -f1)"
  m="$(grep -n '^kubectl delete --ignore-not-found --wait=true --timeout=120s -f -' "$CALLS" | cut -d: -f1)"
  r="$(grep -n '^helm uninstall observability-metrics-prometheus --namespace openchoreo-observability-plane' "$CALLS" | cut -d: -f1)"
  n="$(grep -n '^kubectl delete namespace monitoring' "$CALLS" | cut -d: -f1)"
  [ "$g" -lt "$m" ] && [ "$m" -lt "$r" ] && [ "$r" -lt "$n" ]
  refute grep -q 'delete pvc' "$CALLS"
  [[ "$output" == *"kept the claims prometheus-openchoreo-observability-db-prometheus-openchoreo-observability-0 alertmanager-openchoreo-observability-db-alertmanager-openchoreo-observability-0"* ]]
}

@test "--purge-data also deletes the Prometheus and Alertmanager claims" {
  uninstall --purge-data
  [ "$status" -eq 0 ]
  grep -q 'delete pvc prometheus-openchoreo-observability-db-prometheus-openchoreo-observability-0 alertmanager-openchoreo-observability-db-alertmanager-openchoreo-observability-0' "$CALLS"
}

@test "an unknown flag exits 2 before any change" {
  uninstall --everything
  [ "$status" -eq 2 ]
  [ -z "$(calls)" ]
}
