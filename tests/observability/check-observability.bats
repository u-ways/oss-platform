#!/usr/bin/env bats
# Tests for scripts/observability/check-observability.sh (design D12 of add-observability). Each
# test copies the layer's files into a fixture tree, breaks one rule and expects that check to fail
# naming the problem; the real tree passes. Render tests use the contributor's chart cache and skip
# when it is cold (check-observability re-runs this file once it has filled the cache). The script
# is always called with --no-bats, so the tests never recurse.

load ../helpers
load fixture

setup() {
  obs_setup
  tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/platform/foundation" "$tree/tests/observability" "$tree/scripts"
  cp -R "$REPO_ROOT/platform/observability" "$tree/platform/"
  cp "$REPO_ROOT/platform/foundation/ports.tsv" "$REPO_ROOT/platform/foundation/k3d-config.yaml" "$tree/platform/foundation/"
  cp -R "$REPO_ROOT/tests/observability/promql" "$tree/tests/observability/"
  cp -R "$REPO_ROOT/LICENSES" "$tree/"
  cp "$REPO_ROOT/versions.env" "$REPO_ROOT/NOTICE" "$tree/"
  export OSS_OBSERVABILITY_ROOT="$tree"
  export OSS_CHART_CACHE="$OBS_REAL_CHART_CACHE"
}

check_obs() {
  run "$REPO_ROOT/scripts/observability/check-observability.sh" --no-bats "$@"
}

needs_charts() {
  obs_charts_cached || skip "the chart cache is cold; check-observability runs this test once it is warm"
}

# grafana_render <helm args…>: render Grafana from the fixture tree with extra arguments into a file
grafana_render() {
  bash -c 'set -euo pipefail; source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/observability/lib.sh"
    load_versions; render_grafana "$@"' _ "$@" >"$BATS_TEST_TMPDIR/grafana.yaml"
  export OBS_RENDER_GRAFANA="$BATS_TEST_TMPDIR/grafana.yaml"
}

@test "the real tree passes every offline check" {
  needs_charts
  unset OSS_OBSERVABILITY_ROOT
  check_obs
  [ "$status" -eq 0 ]
  [[ "$output" == *"13 passed, 0 failed"* ]]
}

@test "pins: a malformed digest is named" {
  sed -i 's/^GRAFANA_IMAGE_DIGEST=sha256:/GRAFANA_IMAGE_DIGEST=/' "$tree/versions.env"
  check_obs pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL pins: versions.env: GRAFANA_IMAGE_DIGEST must be sha256:<64 lower-case hex digits>"* ]]
}

@test "pins: a second promtool or Prometheus pin is named" {
  printf 'PROMETHEUS_VERSION=3.14.0\n' >>"$tree/versions.env"
  check_obs pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"a second promtool or Prometheus pin: PROMETHEUS_VERSION"* ]]
}

@test "bats: an empty test directory fails" {
  mkdir -p "$BATS_TEST_TMPDIR/empty"
  OBS_BATS_DIR="$BATS_TEST_TMPDIR/empty" run "$REPO_ROOT/scripts/observability/check-observability.sh" bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL bats: bats found no tests in $BATS_TEST_TMPDIR/empty"* ]]
}

@test "module-render: a PodMonitor selector that needs a label fails" {
  needs_charts
  yq -i '."kube-prometheus-stack".prometheus.prometheusSpec.podMonitorSelector = {"matchLabels": {"release": "x"}}' "$tree/platform/observability/metrics-values.yaml"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *'Prometheus spec.podMonitorSelector is {"matchLabels":{"release":"x"}}, not {}'* ]]
}

@test "module-render: a dropped upstream allowlist entry is named" {
  needs_charts
  yq -i 'del(."kube-prometheus-stack"."kube-state-metrics".metricAllowlist[] | select(. == "kube_pod_labels"))' "$tree/platform/observability/metrics-values.yaml"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"metric kube_pod_labels of the module allowlist is missing"* ]]
}

@test "module-render: the team label missing from the namespace allowlist is named" {
  needs_charts
  sed -i 's/,oss-platform.dev\/team]/]/' "$tree/platform/observability/metrics-values.yaml"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"the namespaces label allowlist lacks oss-platform.dev/team"* ]]
}

@test "module-render: a missing memory limit is named" {
  needs_charts
  yq -i 'del(."kube-prometheus-stack"."kube-state-metrics".resources.limits)' "$tree/platform/observability/metrics-values.yaml"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"no memory request or limit: Deployment/kube-state-metrics container kube-state-metrics"* ]]
}

@test "module-render: a promtool pin that differs from the rendered Prometheus is named" {
  needs_charts
  sed -i 's/^PROMTOOL_VERSION=.*/PROMTOOL_VERSION=3.14.0/' "$tree/versions.env"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"PROMTOOL_VERSION is 3.14.0 but the module runs Prometheus 3.15.1; pin promtool at that version"* ]]
}

@test "module-render: a NodePort Service is named" {
  needs_charts
  yq -i '."kube-prometheus-stack".prometheus.service.type = "NodePort"' "$tree/platform/observability/metrics-values.yaml"
  check_obs module-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"Services that are not ClusterIP: openchoreo-observability-prometheus (NodePort)"* ]]
}

@test "grafana-render: a NodePort that differs from the registry fails" {
  needs_charts
  grafana_render --set service.nodePort=30099
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"the grafana Service is 'NodePort 30099', not 'NodePort 30030'"* ]]
}

@test "grafana-render: a digest passed with its sha256: prefix fails" {
  needs_charts
  grafana_render --set-string "image.sha=$(grep '^GRAFANA_IMAGE_DIGEST=' "$tree/versions.env" | cut -d= -f2)"
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"container grafana runs 'docker.io/grafana/grafana:13.3.2-distroless@sha256:sha256:"* ]]
}

@test "grafana-render: a missing image digest fails" {
  needs_charts
  grafana_render --set-string sidecar.image.sha=
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"container grafana-sc-dashboard runs 'quay.io/kiwigrid/k8s-sidecar:2.14.3', not"* ]]
}

@test "grafana-render: persistence fails (a claim and the root init container)" {
  needs_charts
  grafana_render --set persistence.enabled=true --set initChownData.enabled=true
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"PersistentVolumeClaim/grafana"* ]]
  [[ "$output" == *"the Grafana pod has 1 init containers"* ]]
}

@test "grafana-render: a loader without a memory limit fails" {
  needs_charts
  yq -i 'del(.sidecar.resources.limits)' "$tree/platform/observability/grafana-values.yaml"
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"containers without a memory request and limit: grafana-sc-dashboard"* ]]
}

@test "grafana-render: an Ingress fails" {
  needs_charts
  grafana_render --set ingress.enabled=true
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"Ingress/grafana"* ]]
}

@test "grafana-render: a role that grants secrets fails" {
  needs_charts
  yq -i '.rules[0].resources += ["secrets"]' "$tree/platform/observability/clusterrole-dashboard-reader.yaml"
  check_obs grafana-render
  [ "$status" -eq 1 ]
  [[ "$output" == *"a role bound to Grafana grants secrets"* ]]
}

@test "network-policies: a wrong pod selector fails" {
  needs_charts
  yq -i '.spec.podSelector.matchLabels["operator.prometheus.io/name"] = "other"' "$tree/platform/observability/networkpolicy-prometheus-api.yaml"
  check_obs network-policies
  [ "$status" -eq 1 ]
  [[ "$output" == *"allow-prometheus-api must admit"* ]]
}

@test "network-policies: an extra source namespace fails" {
  needs_charts
  yq -i '.spec.ingress[1].from[0].namespaceSelector.matchExpressions[0].values += ["obs-selftest"]' "$tree/platform/observability/networkpolicy-prometheus-api.yaml"
  check_obs network-policies
  [ "$status" -eq 1 ]
  [[ "$output" == *"allow-prometheus-api must admit"* ]]
}

@test "network-policies: a Grafana policy that admits pods from another namespace fails" {
  needs_charts
  yq -i '.spec.ingress[1].from[0].ipBlock.except = []' "$tree/platform/observability/networkpolicy-grafana.yaml"
  check_obs network-policies
  [ "$status" -eq 1 ]
  [[ "$output" == *"grafana-ingress must admit only the Prometheus pods and addresses outside 10.42.0.0/16, on TCP 3000"* ]]
}

@test "network-policies: a cluster CIDR other than the k3s default fails" {
  needs_charts
  yq -i '.options.k3s.extraArgs += [{"arg": "--cluster-cidr=10.88.0.0/16", "nodeFilters": ["server:*"]}]' "$tree/platform/foundation/k3d-config.yaml"
  check_obs network-policies
  [ "$status" -eq 1 ]
  [[ "$output" == *"k3d-config.yaml sets --cluster-cidr; grafana-ingress assumes the k3s default 10.42.0.0/16"* ]]
}

@test "network-policies: a scrape-access policy without the component selector fails" {
  needs_charts
  yq -i '.spec.podSelector = {}' "$tree/platform/observability/scrape-access-networkpolicy.yaml"
  check_obs network-policies
  [ "$status" -eq 1 ]
  [[ "$output" == *"allow-prometheus-scrape must select only pods with openchoreo.dev/component"* ]]
}

@test "registry: a prometheus row is named" {
  printf 'prometheus\t9090\t30090\tnodeport\t9090\tno\tadd-observability\thttp://localhost:9090\t-\n' >>"$tree/platform/foundation/ports.tsv"
  check_obs registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"port registry row prometheus: Prometheus and Alertmanager are not published"* ]]
  [[ "$output" == *"port registry row prometheus maps port 9090"* ]]
}

@test "rollouts-monitor: a missing honorLabels or a wrong selector fails" {
  yq -i 'del(.spec.endpoints[0].honorLabels)' "$tree/platform/observability/servicemonitor-argo-rollouts.yaml"
  check_obs rollouts-monitor
  [ "$status" -eq 1 ]
  [[ "$output" == *"with honorLabels: true"* ]]
  cp "$REPO_ROOT/platform/observability/servicemonitor-argo-rollouts.yaml" "$tree/platform/observability/"
  yq -i '.spec.selector.matchLabels["app.kubernetes.io/name"] = "argo-rollouts"' "$tree/platform/observability/servicemonitor-argo-rollouts.yaml"
  check_obs rollouts-monitor
  [ "$status" -eq 1 ]
}

@test "dashboards: an edited Argo Rollouts dashboard fails" {
  sed -i 's/"Argo Rollouts"/"Argo Rollouts (edited)"/' "$tree/platform/observability/dashboards/argo-rollouts.json"
  check_obs dashboards
  [ "$status" -eq 1 ]
  [[ "$output" == *"dashboards/argo-rollouts.json has SHA-256"* ]]
}

@test "dashboards: a missing NOTICE entry or licence text fails" {
  grep -v 'argo-rollouts' "$REPO_ROOT/NOTICE" >"$tree/NOTICE"
  rm "$tree/LICENSES/Apache-2.0.txt"
  check_obs dashboards
  [ "$status" -eq 1 ]
  [[ "$output" == *"NOTICE must attribute platform/observability/dashboards/argo-rollouts.json"* ]]
  [[ "$output" == *"LICENSES/Apache-2.0.txt is missing"* ]]
}

@test "dashboards: a target without \$namespace or a hard-coded data source fails" {
  jq '.panels[0].targets[0].expr = "count(kube_namespace_labels)" | .panels[1].datasource.uid = "abc"' \
    "$REPO_ROOT/platform/observability/dashboards/workload-pods.json" >"$tree/platform/observability/dashboards/workload-pods.json"
  check_obs dashboards
  [ "$status" -eq 1 ]
  [[ "$output" == *"hard-coded data source uid abc"* ]]
  [[ "$output" == *"targets without \$namespace in panels: Namespaces"* ]]
}

@test "promql-schema: a duplicate name, a bad expect, an undefined parameter and a missing set are named" {
  yq -i '.sets.platform += [{"name": "pod-info", "query": "up", "expect": "is 1"}] | .sets.teams[0].query = "count(x{team=\"{{squad}}\"})" | del(.sets.rollouts)' \
    "$tree/platform/observability/promql-checks.yaml"
  check_obs promql-schema
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing set rollouts"* ]]
  [[ "$output" == *"duplicate check name pod-info"* ]]
  [[ "$output" == *'check pod-info: expect "is 1" is not "<op> <number>"'* ]]
  [[ "$output" == *"undefined parameter {{squad}}"* ]]
}

@test "promql-rules: an expression that does not parse fails" {
  yq -i '.sets.platform[0].query = "sum((up)"' "$tree/platform/observability/promql-checks.yaml"
  check_obs promql-rules
  [ "$status" -eq 1 ]
  [[ "$output" == *"promtool check rules failed"* ]]
}

@test "promql-cases: a deliberately broken query fails its case" {
  yq -i '(.sets.production[] | select(.name == "production-pods-running") | .query) |= sub("label_openchoreo_dev_environment=\"\{\{production_environment\}\}\""; "label_openchoreo_dev_environment=~\".+\"")' \
    "$tree/platform/observability/promql-checks.yaml"
  check_obs promql-cases
  [ "$status" -eq 1 ]
  [[ "$output" == *"production-pods-running"* ]]
}

@test "single-stack: a second stack in a .sh or .py file outside the layer is named" {
  mkdir -p "$tree/scripts/tools" "$tree/tools"
  printf 'helm install monitoring prometheus-community/kube-prometheus-stack\n' >"$tree/scripts/tools/monitoring.sh"
  printf 'CHART = "kube-prometheus-stack"\n' >"$tree/tools/stack.py"
  printf 'kube-prometheus-stack is fine in prose\n' >"$tree/README.md"
  check_obs single-stack
  [ "$status" -eq 1 ]
  [[ "$output" == *"scripts/tools/monitoring.sh:1: references a second Prometheus stack"* ]]
  [[ "$output" == *"tools/stack.py:1: references a second Prometheus stack"* ]]
  [[ "$output" != *README.md* ]]
}

@test "rollouts-ownership: a second monitor or dashboard copy outside the layer is named" {
  mkdir -p "$tree/platform/progressive-delivery" "$tree/tests/observability/fixtures"
  cat >"$tree/platform/progressive-delivery/monitor.yaml" <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata: {name: argo-rollouts, namespace: argo-rollouts}
spec:
  selector: {matchLabels: {app.kubernetes.io/name: argo-rollouts-metrics}}
  podMetricsEndpoints: [{port: metrics}]
EOF
  cp "$REPO_ROOT/platform/observability/dashboards/argo-rollouts.json" "$tree/platform/progressive-delivery/dashboard.json"
  cp "$REPO_ROOT/platform/observability/dashboards/argo-rollouts.json" "$tree/tests/observability/fixtures/allowed.json"
  check_obs rollouts-ownership
  [ "$status" -eq 1 ]
  [[ "$output" == *"platform/progressive-delivery/monitor.yaml: a second monitor for argo-rollouts-metrics"* ]]
  [[ "$output" == *"platform/progressive-delivery/dashboard.json: a second copy of the Argo Rollouts dashboard"* ]]
  [[ "$output" != *allowed.json* ]]
}

@test "an unknown check is refused" {
  check_obs nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown check 'nope'"* ]]
}
