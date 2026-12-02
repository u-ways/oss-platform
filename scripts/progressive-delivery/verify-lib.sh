# shellcheck shell=bash
# The checks of `just verify-progressive-delivery` (design D13 and the spec's "Read-only
# verification" of add-progressive-delivery). Source it after common.sh, kube.sh and
# progressive-delivery/lib.sh, and call load_versions first. Every function is read-only and
# returns non-zero with one reason line when its check fails.

# shellcheck disable=SC2034 # read by verify-progressive-delivery.sh
VERIFY_CHECKS=(rollouts-crds controller-available dashboard-available plugin-version dashboard-api
  dashboard-read-only dashboard-ingress-policy analysis-template pod-monitor component-type agent-rbac
  rollouts-metrics production-rollouts-healthy)
DASHBOARD_URL="${PD_DASHBOARD_URL:-http://127.0.0.1:3100/rollouts}"
AGENT_SA=system:serviceaccount:openchoreo-data-plane:cluster-agent-dataplane
DASHBOARD_SA=system:serviceaccount:argo-rollouts:argo-rollouts-dashboard

check_rollouts_crds() {
  local crd state missing=()
  for crd in rollouts analysisruns analysistemplates clusteranalysistemplates experiments; do
    state="$(kubectl get crd "$crd.argoproj.io" -o 'jsonpath={.status.conditions[?(@.type=="Established")].status}' 2>/dev/null)" || state=""
    [[ "$state" == True ]] || missing+=("$crd.argoproj.io")
  done
  ((${#missing[@]} == 0)) || { printf 'not Established: %s\n' "${missing[*]}"; return 1; }
}

# _available <deployment>
_available() {
  local got
  got="$(kubectl -n "$ROLLOUTS_NS" get deployment "$1" -o 'jsonpath={.status.availableReplicas}' 2>/dev/null)" || got=""
  [[ "${got:-0}" -ge 1 ]] || { printf 'deployment %s/%s has %s available replicas\n' "$ROLLOUTS_NS" "$1" "${got:-0}"; return 1; }
}

check_controller_available() { _available argo-rollouts; }
check_dashboard_available() { _available argo-rollouts-dashboard; }

check_plugin_version() {
  local first image tag
  first="$(kubectl-argo-rollouts version 2>/dev/null | head -1)" || first=""
  [[ "$first" =~ ^kubectl-argo-rollouts:\ v([0-9]+\.[0-9]+\.[0-9]+)(\+[0-9a-f]{7})?$ ]] ||
    { printf "kubectl-argo-rollouts version prints '%s'\n" "$first"; return 1; }
  [[ "${BASH_REMATCH[1]}" == "$ARGO_ROLLOUTS_VERSION" ]] ||
    { printf 'the plugin is v%s, ARGO_ROLLOUTS_VERSION is %s\n' "${BASH_REMATCH[1]}" "$ARGO_ROLLOUTS_VERSION"; return 1; }
  image="$(kubectl -n "$ROLLOUTS_NS" get deployment argo-rollouts -o 'jsonpath={.spec.template.spec.containers[0].image}')" || return 1
  tag="${image%@*}"
  tag="${tag##*:}"
  [[ "$tag" == "v$ARGO_ROLLOUTS_VERSION" ]] ||
    { printf 'the controller runs %s, not v%s\n' "$image" "$ARGO_ROLLOUTS_VERSION"; return 1; }
}

check_dashboard_api() {
  local body
  body="$(curl -fsS --max-time 10 "$DASHBOARD_URL/api/v1/rollouts/$ROLLOUTS_NS/info" 2>&1)" ||
    { printf 'the dashboard API on %s does not answer: %s\n' "$DASHBOARD_URL" "$body"; return 1; }
  jq -e 'type == "object"' >/dev/null <<<"$body" || { printf 'the dashboard API answered no JSON\n'; return 1; }
}

# _dashboard_refused <verb> <resource> [flag…]: true when the dashboard's service account may not
_dashboard_refused() {
  local answer
  answer="$(kubectl auth can-i "$@" --as="$DASHBOARD_SA" -A 2>/dev/null)" || true
  [[ "$answer" == no ]]
}

# kubectl reads "<resource>/<name>" as an object name, so the status subresource, which a
# promote or an abort patches, is asked about with --subresource.
check_dashboard_read_only() {
  local verb bad=()
  for verb in update patch create delete; do
    _dashboard_refused "$verb" rollouts.argoproj.io || bad+=("$verb rollouts.argoproj.io")
    _dashboard_refused "$verb" rollouts.argoproj.io --subresource=status || bad+=("$verb rollouts.argoproj.io/status")
    _dashboard_refused "$verb" deployments.apps || bad+=("$verb deployments.apps")
  done
  ((${#bad[@]} == 0)) || { printf 'the dashboard may %s\n' "${bad[*]}"; return 1; }
}

check_dashboard_ingress_policy() {
  local policy
  policy="$(kubectl -n "$ROLLOUTS_NS" get networkpolicy argo-rollouts-dashboard-ingress -o json 2>/dev/null)" ||
    { printf 'NetworkPolicy %s/argo-rollouts-dashboard-ingress is missing\n' "$ROLLOUTS_NS"; return 1; }
  jq -e '.spec.podSelector.matchLabels["app.kubernetes.io/name"] == "argo-rollouts-dashboard"
    and .spec.ingress == [{"from": [{"ipBlock": {"cidr": "0.0.0.0/0", "except": ["10.42.0.0/16"]}}], "ports": [{"protocol": "TCP", "port": 3100}]}]' \
    >/dev/null <<<"$policy" || { printf 'the dashboard ingress policy differs from platform/progressive-delivery/argo-rollouts/dashboard-networkpolicy.yaml\n'; return 1; }
}

check_analysis_template() {
  local live want
  live="$(kubectl get clusteranalysistemplate success-rate -o json 2>/dev/null)" ||
    { printf 'ClusterAnalysisTemplate success-rate is missing (just apply-rollout-service)\n'; return 1; }
  want="$(yq -o=json '.spec.metrics' "$PD_DIR/analysis/success-rate.yaml" | jq -c 'map({name, successCondition, query: .provider.prometheus.query})')"
  [[ "$(jq -c '.spec.metrics | map({name, successCondition, query: .provider.prometheus.query})' <<<"$live")" == "$want" ]] ||
    { printf 'the live success-rate template differs from platform/progressive-delivery/analysis/success-rate.yaml (just apply-rollout-service)\n'; return 1; }
}

check_pod_monitor() {
  local pm
  pm="$(kubectl -n "$ROLLOUTS_NS" get podmonitor rollout-service -o json 2>/dev/null)" ||
    { printf 'PodMonitor %s/rollout-service is missing\n' "$ROLLOUTS_NS"; return 1; }
  jq -e '.spec.namespaceSelector.any == true and .spec.selector.matchLabels["oss-platform.dev/scrape"] == "true"
    and .spec.podTargetLabels == ["rollouts-pod-template-hash"]' >/dev/null <<<"$pm" ||
    { printf 'PodMonitor rollout-service differs from platform/progressive-delivery/monitoring/podmonitor.yaml\n'; return 1; }
}

check_component_type() {
  local ct
  ct="$(kubectl get clustercomponenttype rollout-service -o json 2>/dev/null)" ||
    { printf 'ClusterComponentType rollout-service is missing (just apply-rollout-service)\n'; return 1; }
  jq -e '.spec.workloadType == "deployment" and ([.spec.resources[].id] | index("rollout") != null)' >/dev/null <<<"$ct" ||
    { printf 'ClusterComponentType rollout-service renders no Rollout\n'; return 1; }
}

check_agent_rbac() {
  local ns verb answer cat
  ns="$(kubectl get namespaces -l openchoreo.dev/environment=production -o 'jsonpath={.items[0].metadata.name}' 2>/dev/null)" || ns=""
  [[ -n "$ns" ]] || { printf 'no production namespace to ask about\n'; return 1; }
  for verb in create delete; do
    answer="$(kubectl auth can-i "$verb" rollouts.argoproj.io --as="$AGENT_SA" -n "$ns" 2>/dev/null)" || true
    [[ "$answer" == yes ]] || { printf 'the cluster agent cannot %s Rollouts in %s\n' "$verb" "$ns"; return 1; }
  done
  cat="$(kubectl auth can-i create clusteranalysistemplates.argoproj.io --as="$AGENT_SA" 2>/dev/null)" || true
  [[ "$cat" == no ]] || { printf 'the cluster agent may create ClusterAnalysisTemplates\n'; return 1; }
}

# _promql <expr>: the PromQL runner's "<labels>\t<value>" lines, through the API server
_promql() {
  VERIFY_ROWS='' "$ROOT/scripts/observability/promql.sh" query --via apiserver "$1"
}

check_rollouts_metrics() {
  local up rollouts series
  up="$(_promql 'sum(up{job="argo-rollouts-metrics"})' 2>&1)" || { printf 'Prometheus query failed: %s\n' "$up"; return 1; }
  [[ "$(cut -f2 <<<"$up")" =~ ^[1-9] ]] || { printf 'Prometheus does not scrape the Argo Rollouts controller (up: %s)\n' "${up:-no data}"; return 1; }
  rollouts="$(kubectl get rollouts.argoproj.io -A -o name 2>/dev/null | wc -l)"
  ((rollouts > 0)) || return 0
  series="$(_promql 'count(rollout_info{namespace!="argo-rollouts"})' 2>&1 | cut -f2)" || series=0
  [[ "${series%%.*}" -ge 1 ]] || { printf 'no rollout_info series keeps its Rollout namespace\n'; return 1; }
}

check_production_rollouts_healthy() {
  local prod bad
  prod="$(kubectl get namespaces -l openchoreo.dev/environment=production -o json | jq -c '[.items[].metadata.name]')" || return 1
  bad="$(kubectl get rollouts.argoproj.io -A -o json | jq -r --argjson p "$prod" \
    '.items[] | select(.metadata.namespace as $n | $p | index($n)) | select(.status.phase != "Healthy") | "\(.metadata.namespace)/\(.metadata.name) \(.status.phase)"')" || return 1
  [[ -z "$bad" ]] || { printf 'not Healthy: %s\n' "${bad//$'\n'/, }"; return 1; }
}
