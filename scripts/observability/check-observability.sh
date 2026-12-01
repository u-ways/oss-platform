#!/usr/bin/env bash
# The offline checks of the observability layer (design D12 of add-observability), part of
# `just check` and CI. No cluster is needed; the chart archives are the only download, and only
# when the cache is cold. Every check runs, even after another fails.
#
# Usage: scripts/observability/check-observability.sh [--no-bats] [check…]   (default: all)
# Checks:
#   pins                the layer's keys in versions.env are present and well formed, promtool is
#                       in TOOLS_CHECK, and promtool is pinned exactly once
#   charts              both chart archives are cached and match their SHA-256 pins
#   module-render       the module rendered as the install applies it: empty monitor selectors, the
#                       Prometheus version promtool is pinned at, the consumer Service contract,
#                       ClusterIP only, one operator and no Grafana, the kube-state-metrics
#                       superset and namespace labels, memory requests and limits everywhere,
#                       every pod template in a layer selector
#   grafana-render      Grafana rendered as the install applies it: NodePort and root URL from the
#                       registry, no state, images pinned by digest, limits, non-root, no other
#                       exposure, one data source, the loader's namespaces, no Secret access
#   network-policies    allow-prometheus-api, grafana-ingress and the scrape-access template,
#                       against the rendered Prometheus and Grafana pods
#   registry            no port registry row for Prometheus or Alertmanager
#   rollouts-monitor    the Argo Rollouts ServiceMonitor's fields
#   dashboards          valid and unique dashboards, our dashboard's variables, the vendored Argo
#                       Rollouts dashboard's SHA-256, NOTICE and the licence text
#   promql-schema       the checks file's schema
#   promql-rules        promtool check rules over every check query and dashboard expression
#   promql-cases        promtool test rules over tests/observability/promql/cases.yaml
#   single-stack        no second Prometheus stack referenced outside the layer's folders
#   rollouts-ownership  no second Argo Rollouts monitor or dashboard outside the layer's folder
#   bats                bats tests/observability, once the charts are cached; fails on zero tests
# Options: --no-bats leaves out the bats check (its own tests call the script this way)
# Environment: OSS_OBSERVABILITY_ROOT (the tree to check; versions.env and the port registry are
#   read from it unless OSS_PLATFORM_VERSIONS_FILE or OSS_PLATFORM_PORTS_FILE say otherwise),
#   OSS_CHART_CACHE, OBS_RENDER_MODULE and OBS_RENDER_GRAFANA (a rendered file instead of helm
#   template, for tests), OBS_BATS_DIR (default tests/observability)
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

export OSS_PLATFORM_VERSIONS_FILE="${OSS_PLATFORM_VERSIONS_FILE:-$OBS_ROOT/versions.env}"
export OSS_PLATFORM_PORTS_FILE="${OSS_PLATFORM_PORTS_FILE:-$OBS_ROOT/platform/foundation/ports.tsv}"
BATS_DIR="${OBS_BATS_DIR:-$ROOT/tests/observability}"

CHECKS=(pins charts module-render grafana-render network-policies registry rollouts-monitor dashboards
  promql-schema promql-rules promql-cases single-stack rollouts-ownership bats)
KEYS=(OBSERVABILITY_METRICS_CHART OBSERVABILITY_METRICS_VERSION OBSERVABILITY_METRICS_CHART_SHA256
  GRAFANA_CHART GRAFANA_CHART_VERSION GRAFANA_CHART_SHA256 GRAFANA_VERSION GRAFANA_IMAGE_DIGEST
  GRAFANA_SIDECAR_VERSION GRAFANA_SIDECAR_IMAGE_DIGEST ARGO_ROLLOUTS_VERSION
  ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256 PROMTOOL_VERSION PROMTOOL_SHA256_LINUX_AMD64)
CHECKS_FILE="$OBS_DIR/promql-checks.yaml"
WORKLOAD_DASHBOARD="$OBS_DIR/dashboards/workload-pods.json"
ARGO_DASHBOARD="$OBS_DIR/dashboards/argo-rollouts.json"
CASES_FILE="$OBS_ROOT/tests/observability/promql/cases.yaml"
GUARD_DIRS='^(platform/observability|scripts/observability|tests/observability)/'
OWNERSHIP_DIRS='^(platform/observability|tests/observability/fixtures)/'
POD_CIDR=10.42.0.0/16 # k3s's default cluster CIDR; grafana-ingress excludes it
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- helpers -------------------------------------------------------------------------------

# rendered <module|grafana>: the render's path, made once per run
# shellcheck disable=SC2119 # render_module and render_grafana take optional extra helm arguments
rendered() {
  local which=$1 file="$WORK/render-$1.yaml" override
  if [[ "$which" == module ]]; then override="${OBS_RENDER_MODULE:-}"; else override="${OBS_RENDER_GRAFANA:-}"; fi
  if [[ -n "$override" ]]; then
    printf '%s\n' "$override"
    return 0
  fi
  if [[ ! -s "$file" ]]; then
    if [[ "$which" == module ]]; then
      render_module >"$file" || return 1
    else
      render_grafana >"$file" || return 1
    fi
  fi
  printf '%s\n' "$file"
}

# docs <file> <yq filter>: the matching documents of a render, as one JSON array
docs() {
  yq -o=json -I0 "select(.kind != null) | $2" "$1" | jq -s -c '.'
}

# repo_files: the tree's files, relative, one per line (git when it is a repository)
repo_files() {
  if git -C "$OBS_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$OBS_ROOT" ls-files --cached --others --exclude-standard | while IFS= read -r f; do
      if [[ -f "$OBS_ROOT/$f" ]]; then printf '%s\n' "$f"; fi
    done
  else
    (cd "$OBS_ROOT" && find . -type f -not -path './.git/*' | sed 's|^\./||')
  fi | LC_ALL=C sort
}

# --- checks --------------------------------------------------------------------------------

check_pins() {
  local key status=0 extra
  load_versions
  for key in "${KEYS[@]}"; do
    [[ -n "${!key:-}" ]] || { printf 'versions.env: missing %s\n' "$key"; status=1; }
  done
  ((status == 0)) || return 1
  for key in OBSERVABILITY_METRICS_VERSION GRAFANA_CHART_VERSION GRAFANA_VERSION GRAFANA_SIDECAR_VERSION PROMTOOL_VERSION; do
    [[ "${!key}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
      { printf 'versions.env: %s=%s must be a bare version N.N.N\n' "$key" "${!key}"; status=1; }
  done
  for key in OBSERVABILITY_METRICS_CHART_SHA256 GRAFANA_CHART_SHA256 ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256 PROMTOOL_SHA256_LINUX_AMD64; do
    [[ "${!key}" =~ ^[0-9a-f]{64}$ ]] ||
      { printf 'versions.env: %s must be 64 lower-case hex digits\n' "$key"; status=1; }
  done
  for key in GRAFANA_IMAGE_DIGEST GRAFANA_SIDECAR_IMAGE_DIGEST; do
    [[ "${!key}" =~ ^sha256:[0-9a-f]{64}$ ]] ||
      { printf 'versions.env: %s must be sha256:<64 lower-case hex digits>\n' "$key"; status=1; }
  done
  for key in OBSERVABILITY_METRICS_CHART GRAFANA_CHART; do
    [[ "${!key}" =~ ^oci://[a-z0-9.-]+/[a-z0-9./_-]+$ ]] ||
      { printf 'versions.env: %s must be an oci:// chart reference\n' "$key"; status=1; }
  done
  [[ " ${TOOLS_CHECK:-} " == *" promtool "* ]] ||
    { printf 'versions.env: promtool is not in TOOLS_CHECK\n'; status=1; }
  extra="$(grep -oE '^(PROMTOOL|PROMETHEUS)_[A-Z0-9_]*' "$OSS_PLATFORM_VERSIONS_FILE" |
    grep -vE '^PROMTOOL_(VERSION|SHA256_[A-Z0-9_]+)$' || true)"
  if [[ -n "$extra" ]]; then
    printf 'versions.env: a second promtool or Prometheus pin: %s (PROMTOOL_VERSION is the only one)\n' "${extra//$'\n'/, }"
    status=1
  fi
  return "$status"
}

check_charts() {
  load_versions "${KEYS[@]}"
  require_cmd helm sha256sum
  obs_fetch_chart module >/dev/null && obs_fetch_chart grafana >/dev/null
}

check_module_render() {
  local file archive prom svc problems=() upstream ours args name want got bad
  load_versions "${KEYS[@]}"
  file="$(rendered module)" || return 1
  prom="$(docs "$file" 'select(.kind == "Prometheus")')"
  [[ "$(jq length <<<"$prom")" == 1 ]] || { printf 'the module renders %s Prometheus resources, not 1\n' "$(jq length <<<"$prom")"; return 1; }
  for name in serviceMonitor podMonitor probe scrapeConfig rule; do
    for want in "${name}Selector" "${name}NamespaceSelector"; do
      got="$(jq -c --arg k "$want" '.[0].spec[$k]' <<<"$prom")"
      [[ "$got" == "{}" ]] || problems+=("Prometheus spec.$want is $got, not {} (every monitor must be selected without a release label)")
    done
  done
  got="$(jq -c '.[0].spec.resources | [.requests.memory, .limits.memory]' <<<"$prom")"
  [[ "$got" != *null* ]] || problems+=("Prometheus spec.resources needs a memory request and limit")
  got="$(docs "$file" 'select(.kind == "Alertmanager")' | jq -c '[.[].spec.resources | .requests.memory, .limits.memory]')"
  [[ "$got" != *null* && "$got" != "[]" ]] || problems+=("Alertmanager spec.resources needs a memory request and limit")
  # promtool checks the rules offline, so it must be the version of the Prometheus that runs them
  got="$(jq -r '.[0].spec.version // ""' <<<"$prom")"
  got="${got#v}"
  got="${got%%-*}"
  [[ "$got" == "$PROMTOOL_VERSION" ]] ||
    problems+=("PROMTOOL_VERSION is $PROMTOOL_VERSION but the module runs Prometheus ${got:-(no spec.version)}; pin promtool at that version")

  svc="$(docs "$file" "select(.kind == \"Service\" and .metadata.name == \"$OBS_PROMETHEUS_SERVICE\")")"
  got="$(jq -c '[.[0].spec.ports[]? | select(.port == '"$OBS_PROMETHEUS_PORT"') | .targetPort]' <<<"$svc")"
  [[ "$got" == "[9090]" ]] ||
    problems+=("Service $OBS_PROMETHEUS_SERVICE must map port $OBS_PROMETHEUS_PORT to 9090 (the consumer URL contract), got $got")
  bad="$(docs "$file" 'select(.kind == "Service" and (.spec.type // "ClusterIP") != "ClusterIP")' | jq -r '.[] | "\(.metadata.name) (\(.spec.type))"')"
  [[ -z "$bad" ]] || problems+=("Services that are not ClusterIP: ${bad//$'\n'/, }")
  got="$(docs "$file" 'select(.kind == "Deployment" and ([.spec.template.spec.containers[].image | select(test("/prometheus-operator/prometheus-operator:"))] | length > 0))' | jq length)"
  [[ "$got" == 1 ]] || problems+=("the module renders $got prometheus-operator Deployments, not 1")
  bad="$(docs "$file" 'select((.metadata.labels."app.kubernetes.io/name" // "") == "grafana" or ([.. | select(tag == "!!str" and test("grafana/grafana:"))] | length > 0))' | jq -r '.[] | "\(.kind)/\(.metadata.name)"')"
  [[ -z "$bad" ]] || problems+=("the module renders Grafana objects: ${bad//$'\n'/, }")

  # kube-state-metrics: a superset of the module's own lists, plus the namespace label keys
  archive="$(obs_fetch_chart module)" || return 1
  upstream="$(helm show values "$archive" | yq -o=json -I0 '."kube-prometheus-stack"."kube-state-metrics"')"
  args="$(docs "$file" 'select(.kind == "Deployment" and .metadata.name == "kube-state-metrics")' | jq -r '.[0].spec.template.spec.containers[0].args[]')"
  ours="$(jq -n -c --arg a "$args" '
    ($a | split("\n")) as $l
    | def arg($n): ([$l[] | select(startswith("--" + $n + "="))][0] // "" | sub("^--" + $n + "="; ""));
    { collectors: (arg("resources") | split(",")),
      metrics: (arg("metric-allowlist") | split(",")),
      labels: (arg("metric-labels-allowlist") | [scan("([a-z]+)=\\[([^]]*)\\]") | {(.[0]): (.[1] | split(","))}] | add // {}) }')"
  while IFS= read -r bad; do
    [[ -n "$bad" ]] && problems+=("$bad")
  done < <(jq -r --argjson o "$ours" '
    ([.collectors[]? | select(. as $c | $o.collectors | index($c) | not) | "kube-state-metrics: collector \(.) of the module is missing"]
    + [.metricAllowlist[]? | select(. as $m | $o.metrics | index($m) | not) | "kube-state-metrics: metric \(.) of the module allowlist is missing"]
    + [.metricLabelsAllowlist[]? | capture("^(?<r>[a-z]+)=\\[(?<l>[^]]*)\\]") | .r as $r | .l | split(",")[]
        | select(. as $k | ($o.labels[$r] // []) | index($k) | not) | "kube-state-metrics: label \(.) of \($r) in the module allowlist is missing"])[]' <<<"$upstream")
  for name in openchoreo.dev/environment oss-platform.dev/team; do
    jq -e --arg k "$name" '(.labels.namespaces // []) | index($k)' >/dev/null <<<"$ours" ||
      problems+=("kube-state-metrics: the namespaces label allowlist lacks $name")
  done
  for name in kube_namespace_labels kube_pod_container_status_ready kube_pod_container_status_restarts_total; do
    jq -e --arg k "$name" '.metrics | index($k)' >/dev/null <<<"$ours" ||
      problems+=("kube-state-metrics: the metric allowlist lacks $name")
  done

  # Memory requests and limits on every Deployment and Job container, and the config reloader
  bad="$(docs "$file" 'select(.kind == "Deployment" or .kind == "Job")' | jq -r '.[] | . as $o
    | (.spec.template.spec.containers + (.spec.template.spec.initContainers // []))[]
    | select((.resources.requests.memory // null) == null or (.resources.limits.memory // null) == null)
    | "\($o.kind)/\($o.metadata.name) container \(.name)"')"
  [[ -z "$bad" ]] || problems+=("no memory request or limit: ${bad//$'\n'/, }")
  got="$(docs "$file" 'select(.kind == "Deployment" and .metadata.name == "prometheus-operator")' |
    jq -r '[.[0].spec.template.spec.containers[0].args[] | select(test("^--config-reloader-memory-(request|limit)=")) | select(test("=0$") | not)] | length')"
  [[ "$got" == 2 ]] || problems+=("the operator's config-reloader has no memory request and limit (prometheusOperator.prometheusConfigReloader.resources)")

  # Every pod template is in a layer selector (design D11)
  bad="$(docs "$file" 'select(.kind == "Deployment" or .kind == "Job")' | jq -r --arg rel "$OBS_MODULE_RELEASE" --arg app "$OBS_ADAPTER" '.[]
    | select((.spec.template.metadata.labels."app.kubernetes.io/instance" // "") != $rel and (.spec.template.metadata.labels.app // "") != $app)
    | "\(.kind)/\(.metadata.name)"')"
  [[ -z "$bad" ]] || problems+=("pod templates outside the layer selectors: ${bad//$'\n'/, }")

  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_grafana_render() {
  local file problems=() node workstation dep got want bad ds rules
  load_versions "${KEYS[@]}"
  file="$(rendered grafana)" || return 1
  node="$(obs_registry node)" || return 1
  workstation="$(obs_registry workstation)" || return 1

  got="$(docs "$file" 'select(.kind == "Service" and .metadata.name == "grafana")' | jq -r '.[0] | "\(.spec.type) \(.spec.ports[0].nodePort)"')"
  [[ "$got" == "NodePort $node" ]] || problems+=("the grafana Service is '$got', not 'NodePort $node' (the port registry's grafana row)")
  got="$(docs "$file" 'select(.kind == "ConfigMap" and .metadata.name == "grafana")' | jq -r '.[0].data["grafana.ini"]' |
    sed -n 's/^root_url *= *//p')"
  [[ "$got" == "http://localhost:$workstation" ]] || problems+=("grafana.ini root_url is '$got', not http://localhost:$workstation")
  bad="$(docs "$file" 'select(.kind == "PersistentVolumeClaim" or .kind == "Pod" or .kind == "Ingress" or .kind == "HTTPRoute" or (.kind == "Service" and .spec.type == "LoadBalancer"))' | jq -r '.[] | "\(.kind)/\(.metadata.name)"')"
  [[ -z "$bad" ]] || problems+=("unexpected objects (no state, no test pod, no other exposure): ${bad//$'\n'/, }")

  dep="$(docs "$file" 'select(.kind == "Deployment" and .metadata.name == "grafana")')"
  [[ "$(jq length <<<"$dep")" == 1 ]] || { printf 'the Grafana render has no Deployment grafana\n'; return 1; }
  got="$(jq '.[0].spec.template.spec.initContainers // [] | length' <<<"$dep")"
  [[ "$got" == 0 ]] || problems+=("the Grafana pod has $got init containers (init-chown-data runs as root)")
  for want in "grafana docker.io/grafana/grafana:${GRAFANA_VERSION}-distroless@${GRAFANA_IMAGE_DIGEST}" \
    "grafana-sc-dashboard quay.io/kiwigrid/k8s-sidecar:${GRAFANA_SIDECAR_VERSION}@${GRAFANA_SIDECAR_IMAGE_DIGEST}"; do
    got="$(jq -r --arg n "${want%% *}" '.[0].spec.template.spec.containers[] | select(.name == $n) | .image' <<<"$dep")"
    if [[ "$got" != "${want#* }" || ! "$got" =~ @sha256:[0-9a-f]{64}$ ]]; then
      problems+=("container ${want%% *} runs '$got', not ${want#* }")
    fi
  done
  bad="$(jq -r '.[0].spec.template.spec.containers[] | select((.resources.requests.memory // null) == null or (.resources.limits.memory // null) == null) | .name' <<<"$dep")"
  [[ -z "$bad" ]] || problems+=("containers without a memory request and limit: ${bad//$'\n'/, }")
  bad="$(jq -r '.[0].spec.template.spec as $s | ($s.containers + ($s.initContainers // []))[]
    | (.securityContext // {}) as $c | ($s.securityContext // {}) as $p
    | select(((($c.runAsNonRoot // $p.runAsNonRoot // false) == true) or ((($c.runAsUser // $p.runAsUser // 0)) > 0)) | not) | .name' <<<"$dep")"
  [[ -z "$bad" ]] || problems+=("containers that may run as root: ${bad//$'\n'/, }")
  got="$(jq -r '.[0].spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard") | .env[] | select(.name == "NAMESPACE") | .value' <<<"$dep")"
  [[ "$got" == "$OBS_GRAFANA_NS,falco-system" ]] || problems+=("the dashboard loader watches '$got', not $OBS_GRAFANA_NS,falco-system")

  ds="$(docs "$file" 'select(.kind == "ConfigMap" and .metadata.name == "grafana")' | jq -r '.[0].data["datasources.yaml"] // ""' | yq -o=json -I0 '.datasources // []')"
  got="$(jq -r '[.[] | "\(.uid) \(.type) \(.url) \(.isDefault)"] | join(";")' <<<"$ds")"
  [[ "$got" == "prometheus prometheus $OBS_PROMETHEUS_URL true" ]] ||
    problems+=("the data sources are '$got', not exactly one: uid prometheus, type prometheus, $OBS_PROMETHEUS_URL, default")

  # No role bound to Grafana grants Secrets: rendered roles and the repository's role
  rules="$(docs "$file" 'select(.kind == "ClusterRole" or .kind == "Role")' | jq -c '[.[] | .rules[]?]')"
  rules="$(jq -c --argjson r "$rules" '$r + (.rules // [])' <<<"$(yq -o=json -I0 '.' "$OBS_DIR/clusterrole-dashboard-reader.yaml")")"
  if jq -e '[.[] | .resources[]? | select(. == "secrets" or . == "*")] | length > 0' >/dev/null <<<"$rules"; then
    problems+=("a role bound to Grafana grants secrets")
  fi
  got="$(docs "$file" 'select(.kind == "ClusterRoleBinding" or .kind == "RoleBinding")' | jq -r '[.[].roleRef.name] | unique | join(" ")')"
  [[ "$got" == grafana-dashboard-reader ]] || problems+=("Grafana's service account is bound to '$got', not only grafana-dashboard-reader")

  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_network_policies() {
  local file prom_labels policy want got problems=()
  load_versions "${KEYS[@]}"
  file="$(rendered module)" || return 1
  prom_labels="$(docs "$file" 'select(.kind == "Prometheus")' | jq -c '{"app.kubernetes.io/name": "prometheus", "operator.prometheus.io/name": .[0].metadata.name}')"
  got="$(docs "$file" "select(.kind == \"Service\" and .metadata.name == \"$OBS_PROMETHEUS_SERVICE\")" | jq -c '.[0].spec.selector')"
  [[ "$(jq -S -c . <<<"$got")" == "$(jq -S -c . <<<"$prom_labels")" ]] ||
    problems+=("the Prometheus pods are labelled $prom_labels, but Service $OBS_PROMETHEUS_SERVICE selects $got")

  policy="$(yq -o=json -I0 '.' "$OBS_DIR/networkpolicy-prometheus-api.yaml")"
  want="$(jq -n -c --argjson l "$prom_labels" --arg ns "$OBS_NS" '{
    namespace: $ns, podSelector: {matchLabels: $l}, policyTypes: ["Ingress"],
    ingress: [{from: [{podSelector: {}}]},
      {from: [{namespaceSelector: {matchExpressions: [{key: "kubernetes.io/metadata.name", operator: "In", values: ["argo-rollouts", "monitoring"]}]}}],
       ports: [{protocol: "TCP", port: 9090}]}]}')"
  got="$(jq -c '{namespace: .metadata.namespace, podSelector: .spec.podSelector, policyTypes: .spec.policyTypes,
    ingress: [.spec.ingress[]? | .from |= map(if .namespaceSelector.matchExpressions then .namespaceSelector.matchExpressions |= map(.values |= sort) else . end)]}
    + (if .spec.egress then {egress: .spec.egress} else {} end)' <<<"$policy")"
  [[ "$(jq -S -c . <<<"$got")" == "$(jq -S -c . <<<"$want")" ]] ||
    problems+=("allow-prometheus-api must admit the same namespace (any port) and monitoring and argo-rollouts (TCP 9090) to the Prometheus pods only; it is $got")

  policy="$(yq -o=json -I0 '.' "$OBS_DIR/scrape-access-networkpolicy.yaml")"
  want="$(jq -n -c --argjson l "$prom_labels" --arg ns "$OBS_NS" '{
    name: "allow-prometheus-scrape", namespace: null,
    podSelector: {matchExpressions: [{key: "openchoreo.dev/component", operator: "Exists"}]},
    policyTypes: ["Ingress"],
    ingress: [{from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": $ns}}, podSelector: {matchLabels: $l}}]}]}')"
  got="$(jq -c '{name: .metadata.name, namespace: .metadata.namespace, podSelector: .spec.podSelector,
    policyTypes: .spec.policyTypes, ingress: .spec.ingress} + (if .spec.egress then {egress: .spec.egress} else {} end)' <<<"$policy")"
  [[ "$(jq -S -c . <<<"$got")" == "$(jq -S -c . <<<"$want")" ]] ||
    problems+=("allow-prometheus-scrape must select only pods with openchoreo.dev/component, have no namespace and admit only the Prometheus pods; it is $got")

  # grafana-ingress: the rendered Grafana pod, port 3000, from Prometheus and outside the pod network
  policy="$(yq -o=json -I0 '.' "$OBS_DIR/networkpolicy-grafana.yaml")"
  want="$(jq -n -c --argjson l "$prom_labels" --arg ns "$OBS_NS" --arg gns "$OBS_GRAFANA_NS" --arg cidr "$POD_CIDR" '{
    namespace: $gns, podSelector: {matchLabels: {"app.kubernetes.io/name": "grafana"}}, policyTypes: ["Ingress"],
    ingress: [{from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": $ns}}, podSelector: {matchLabels: $l}}],
               ports: [{protocol: "TCP", port: 3000}]},
              {from: [{ipBlock: {cidr: "0.0.0.0/0", except: [$cidr]}}], ports: [{protocol: "TCP", port: 3000}]}]}')"
  got="$(jq -c '{namespace: .metadata.namespace, podSelector: .spec.podSelector, policyTypes: .spec.policyTypes,
    ingress: .spec.ingress} + (if .spec.egress then {egress: .spec.egress} else {} end)' <<<"$policy")"
  [[ "$(jq -S -c . <<<"$got")" == "$(jq -S -c . <<<"$want")" ]] ||
    problems+=("grafana-ingress must admit only the Prometheus pods and addresses outside $POD_CIDR, on TCP 3000, to the Grafana pod; it is $got")
  file="$(rendered grafana)" || return 1
  got="$(docs "$file" 'select(.kind == "Deployment" and .metadata.name == "grafana")' | jq -r '.[0].spec.template
    | "\(.metadata.labels."app.kubernetes.io/name") \([.spec.containers[] | select(.name == "grafana") | .ports[]? | select(.name == "grafana") | .containerPort] | join(","))"')"
  [[ "$got" == "grafana 3000" ]] ||
    problems+=("grafana-ingress expects a pod labelled app.kubernetes.io/name=grafana with its port grafana on 3000; the render has '$got'")
  if grep -q -- '--cluster-cidr' "$OBS_ROOT/platform/foundation/k3d-config.yaml" 2>/dev/null; then
    problems+=("platform/foundation/k3d-config.yaml sets --cluster-cidr; grafana-ingress assumes the k3s default $POD_CIDR")
  fi

  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_registry() {
  local row name server node workstation problems=() fields=()
  # shellcheck source=scripts/lib/ports.sh
  source "$ROOT/scripts/lib/ports.sh"
  ports_load || return 1
  for row in "${PORTS_ROWS[@]}"; do
    IFS=$'\t' read -ra fields <<<"$row"
    name=${fields[0]} server=${fields[1]} node=${fields[2]} workstation=${fields[4]}
    case "$name" in
      prometheus* | alertmanager*) problems+=("port registry row $name: Prometheus and Alertmanager are not published (query them with just query-prometheus or Grafana Explore)") ;;
    esac
    for port in "$server" "$node" "$workstation"; do
      case "$port" in
        9090 | 9091 | 9093) problems+=("port registry row $name maps port $port, a Prometheus or Alertmanager port; neither is published") ;;
      esac
    done
  done
  [[ "$(ports_field grafana kind 2>/dev/null)" == nodeport ]] || problems+=("the port registry has no nodeport row named grafana")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_rollouts_monitor() {
  local got want
  got="$(yq -o=json -I0 '.' "$OBS_DIR/servicemonitor-argo-rollouts.yaml" | jq -S -c '{kind, name: .metadata.name, namespace: .metadata.namespace,
    namespaceSelector: .spec.namespaceSelector, selector: .spec.selector, jobLabel: .spec.jobLabel,
    endpoints: [.spec.endpoints[]? | {port, honorLabels}]}')"
  want="$(jq -S -c -n '{kind: "ServiceMonitor", name: "argo-rollouts", namespace: "monitoring",
    namespaceSelector: {matchNames: ["argo-rollouts"]}, selector: {matchLabels: {"app.kubernetes.io/name": "argo-rollouts-metrics"}},
    jobLabel: null, endpoints: [{port: "metrics", honorLabels: true}]}')"
  [[ "$got" == "$want" ]] || {
    printf 'servicemonitor-argo-rollouts.yaml must select app.kubernetes.io/name: argo-rollouts-metrics in argo-rollouts on port metrics with honorLabels: true (job argo-rollouts-metrics); it is %s\n' "$got"
    return 1
  }
}

check_dashboards() {
  local file problems=() got
  load_versions ARGO_ROLLOUTS_VERSION ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256
  for file in "$OBS_DIR"/dashboards/*.json; do
    jq -e '.uid and .title' >/dev/null 2>&1 <"$file" || problems+=("${file#"$OBS_ROOT"/}: not a dashboard model with a uid and a title")
  done
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
  got="$(jq -s -r '(group_by(.uid)[] | select(length > 1) | "duplicate uid \(.[0].uid)"), (group_by(.title)[] | select(length > 1) | "duplicate title \(.[0].title)")' "$OBS_DIR"/dashboards/*.json)"
  [[ -z "$got" ]] || problems+=("$got")

  [[ "$(jq -r '[.templating.list[] | select(.type == "datasource" and .name == "datasource" and .query == "prometheus")] | length' "$WORKLOAD_DASHBOARD")" == 1 ]] ||
    problems+=("workload-pods.json: needs a datasource variable named datasource of type prometheus")
  got="$(jq -r '[.. | objects | select(has("datasource")) | .datasource | select(type == "object") | .uid | select(. != "${datasource}" and . != "$datasource")] | unique | join(", ")' "$WORKLOAD_DASHBOARD")"
  [[ -z "$got" ]] || problems+=("workload-pods.json: hard-coded data source uid $got; use \${datasource}")
  got="$(jq -r '.panels[] | . as $p | .targets[]? | select((.expr // "") | contains("$namespace") | not) | $p.title' "$WORKLOAD_DASHBOARD")"
  [[ -z "$got" ]] || problems+=("workload-pods.json: targets without \$namespace in panels: ${got//$'\n'/, }")

  got="$(sha256sum "$ARGO_DASHBOARD" | cut -d' ' -f1)"
  [[ "$got" == "$ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256" ]] ||
    problems+=("dashboards/argo-rollouts.json has SHA-256 $got, not ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256; it must be upstream's file unmodified (just update-rollouts-dashboard)")
  if [[ ! -f "$OBS_ROOT/NOTICE" ]] ||
    ! grep -qF "platform/observability/dashboards/argo-rollouts.json" "$OBS_ROOT/NOTICE" ||
    ! grep -qF "argo-rollouts/blob/v${ARGO_ROLLOUTS_VERSION#v}/examples/dashboard.json" "$OBS_ROOT/NOTICE"; then
    problems+=("NOTICE must attribute platform/observability/dashboards/argo-rollouts.json to Argo Rollouts v${ARGO_ROLLOUTS_VERSION#v} (examples/dashboard.json)")
  fi
  [[ -f "$OBS_ROOT/LICENSES/Apache-2.0.txt" ]] || problems+=("LICENSES/Apache-2.0.txt is missing (Apache-2.0 section 4)")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_promql_schema() {
  local json problems=()
  json="$(yq -o=json -I0 '.' "$CHECKS_FILE")" || return 1
  mapfile -t problems < <(jq -r '
    def dur: test("^[0-9]+[sm]?$");
    (if .version != 1 then "version must be 1" else empty end),
    (["platform", "rollouts", "production", "teams"] - (.sets | keys) | .[] | "missing set \(.)"),
    ([.sets[][] | .name] | group_by(.)[] | select(length > 1) | "duplicate check name \(.[0])"),
    (.sets | to_entries[] | .key as $s | .value[] | . as $c
      | (if (.name // "" | test("^[a-z0-9][a-z0-9-]*$") | not) then "set \($s): a check needs a kebab-case name" else empty end),
        (if (.query // "") == "" then "check \(.name): no query" else empty end),
        (if (.expect // "" | test("^(==|!=|>=|<=|>|<) +([-+]?[0-9.]+([eE][-+]?[0-9]+)?|\\{\\{[a-z_][a-z0-9_]*\\}\\})$") | not)
         then "check \(.name): expect \"\(.expect)\" is not \"<op> <number>\"" else empty end),
        (if (.window // "1s" | tostring | dur | not) then "check \(.name): bad window" else empty end)),
    ((.params // {}) as $p | [.sets[][] | (.query // ""), (.expect // "") | scan("\\{\\{([a-z_][a-z0-9_]*)\\}\\}")[]] | unique[]
      | select(. as $k | $p | has($k) | not) | "undefined parameter {{\(.)}}"),
    (if ((.defaults.window // "120s") | tostring | dur) and ((.defaults.interval // "10s") | tostring | dur) then empty else "bad defaults" end)' <<<"$json")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

check_promql_rules() {
  local checks out
  require_cmd promtool
  checks="$(yq -o=json -I0 '.' "$CHECKS_FILE")" || return 1
  {
    # every check query, with each parameter filled by its default or a safe placeholder
    jq -c '.params as $p | .sets | to_entries[] | .key as $s | .value[]
      | {record: ("check:" + $s + ":" + (.name | gsub("-"; "_"))),
         expr: (reduce ($p | to_entries[]) as $e (.query; gsub("\\{\\{" + $e.key + "\\}\\}"; ($e.value // "placeholder" | tostring))))}' <<<"$checks"
    local f
    for f in "$OBS_DIR"/dashboards/*.json; do
      obs_dashboard_targets <"$f" | jq -c '{record: ("dashboard:" + (.uid | gsub("[^A-Za-z0-9_]"; "_")) + ":" + (.panel | gsub("[^A-Za-z0-9_]"; "_"))), expr}'
    done
  } | jq -s '{groups: [{name: "oss-platform-observability", rules: .}]}' >"$WORK/rules.json"
  out="$(promtool check rules "$WORK/rules.json" 2>&1)" || {
    printf 'promtool check rules failed:\n%s\n' "$out"
    return 1
  }
}

check_promql_cases() {
  local out
  require_cmd promtool
  [[ -f "$CASES_FILE" ]] || { printf '%s is missing\n' "${CASES_FILE#"$OBS_ROOT"/}"; return 1; }
  obs_promtool_tests "$CASES_FILE" "$CHECKS_FILE" "$WORKLOAD_DASHBOARD" >"$WORK/cases.json" || return 1
  out="$(cd "$WORK" && promtool test rules cases.json 2>&1)" || {
    printf 'promtool test rules failed:\n%s\n' "$out"
    return 1
  }
}

check_single_stack() {
  local patterns hits=""
  patterns="$(grep -vE '^[[:space:]]*(#|$)' "$OBS_DIR/guard-patterns.txt")" || return 1
  while IFS= read -r f; do
    [[ "$f" =~ $GUARD_DIRS ]] && continue
    [[ "$f" =~ \.(yaml|yml|json|sh|py|toml|just)$ || "${f##*/}" == justfile ]] || continue
    hits+="$(grep -nF -- "$patterns" "$OBS_ROOT/$f" 2>/dev/null | cut -d: -f1 | sed "s|^|$f:|;s|\$|: references a second Prometheus stack (OpenChoreo's metrics module is the only one)|")"$'\n'
  done < <(repo_files)
  hits="$(sed '/^$/d' <<<"$hits")"
  [[ -z "$hits" ]] || { printf '%s\n' "$hits"; return 1; }
}

check_rollouts_ownership() {
  local hits=() f n
  while IFS= read -r f; do
    [[ "$f" =~ $OWNERSHIP_DIRS ]] && continue
    case "$f" in
      *.yaml | *.yml)
        grep -qF argo-rollouts-metrics "$OBS_ROOT/$f" 2>/dev/null || continue
        n="$(yq -N '[.. | select(tag == "!!map" and (.kind == "ServiceMonitor" or .kind == "PodMonitor"))
          | select([.spec.selector | .. | select(. == "argo-rollouts-metrics")] | length > 0)] | length' "$OBS_ROOT/$f" 2>/dev/null | awk '{s += $1} END {print s + 0}')"
        ((n == 0)) || hits+=("$f: a second monitor for argo-rollouts-metrics; platform/observability/servicemonitor-argo-rollouts.yaml is the only one")
        ;;
      *.json)
        if grep -qE '"uid"[[:space:]]*:[[:space:]]*"9zNpieqik"' "$OBS_ROOT/$f" 2>/dev/null; then
          hits+=("$f: a second copy of the Argo Rollouts dashboard (uid 9zNpieqik); platform/observability/dashboards/argo-rollouts.json is the only one")
        fi
        ;;
    esac
  done < <(repo_files)
  ((${#hits[@]} == 0)) || { printf '%s\n' "${hits[@]}"; return 1; }
}

check_bats() {
  local count out
  require_cmd bats
  count="$(bats --count "$BATS_DIR" 2>/dev/null)" || count=0
  [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]] || { printf 'bats found no tests in %s\n' "$BATS_DIR"; return 1; }
  out="$(bats "$BATS_DIR" 2>&1)" || {
    grep -E '^not ok' <<<"$out" || true
    printf '%s\n' "$out"
    return 1
  }
}

run_bats=1
selected=()
for arg in "$@"; do
  case "$arg" in
    --no-bats) run_bats="" ;;
    *) selected+=("$arg") ;;
  esac
done
if ((${#selected[@]} == 0)); then
  selected=("${CHECKS[@]}")
  [[ -n "$run_bats" ]] || selected=("${selected[@]/bats/}")
fi
for c in "${selected[@]}"; do
  [[ -z "$c" || " ${CHECKS[*]} " == *" $c "* ]] || die "unknown check '$c' (checks: ${CHECKS[*]})"
done
for c in "${selected[@]}"; do
  [[ -n "$c" ]] || continue
  check "$c" "check_${c//-/_}"
done
report_exit
