# shellcheck shell=bash
# Helpers for the observability layer (design D2 to D17 of add-observability). Source it after
# common.sh and call load_versions first. It sets no shell options and talks to no cluster unless
# a function says so (those need scripts/lib/kube.sh).
#
#   OBS_ROOT                    the tree the layer reads (OSS_OBSERVABILITY_ROOT overrides $ROOT in
#                               tests and in check-observability's fixture runs)
#   OBS_DIR                     $OBS_ROOT/platform/observability
#   OBS_CHART_CACHE             verified chart archives (OSS_CHART_CACHE, default
#                               ~/.cache/oss-platform/charts, shared with the other layers)
#   OBS_NS, OBS_GRAFANA_NS      openchoreo-observability-plane, monitoring
#   OBS_MODULE_RELEASE          observability-metrics-prometheus (Helm release, in OBS_NS)
#   OBS_GRAFANA_RELEASE         grafana (Helm release, in OBS_GRAFANA_NS)
#   OBS_PROMETHEUS_URL          the consumer contract: the Prometheus Service URL in the cluster
#   OBS_PROMETHEUS_PROXY        the same Service through the Kubernetes API server proxy
#   OBS_GRAFANA_PROXY           Grafana's Service through the API server proxy (unauthenticated
#                               health checks; no dependency on the host port)
#   OBS_LAYER_SELECTORS         "<namespace> <label selector>" lines that together select the
#                               layer's pods and nothing else (design D11)
#
#   obs_registry <column>       print one column of the port registry's grafana row
#   obs_fetch_chart <module|grafana>
#                               print the path of the chart archive: pulled into OBS_CHART_CACHE
#                               when missing, then checked with sha256sum -c against its pin. A
#                               mismatch deletes the archive and dies naming the chart, so nothing
#                               is left to install
#   obs_module_args             set OBS_MODULE_ARGS: the helm arguments after the chart
#   obs_grafana_args            set OBS_GRAFANA_ARGS: the same for Grafana, with the node port and
#                               root URL from the registry and both image digests as bare hex
#   render_module [helm args…]  helm template the module exactly as the install applies it
#   render_grafana [helm args…] the same for Grafana
#   obs_layer_pods              print the layer's pods as one JSON array (needs kube.sh)
#   obs_grafana_url             print http://127.0.0.1:<server port>, Grafana on the server
#   obs_grafana_credentials     set OBS_GRAFANA_USER and OBS_GRAFANA_PASSWORD from the Secret
#                               (needs kube.sh); never prints them
#   obs_grafana_curl <path> [curl args…]
#                               curl Grafana with the Secret's credentials on stdin (--config -),
#                               so they never appear in an argument list; prints the body, then a
#                               line with the HTTP status
#   obs_dashboard_targets       read one dashboard model (JSON) on stdin and print one JSON line
#                               per query target: {uid, dashboard, panel, type, expr}, with the
#                               data source type resolved and the variables replaced for an
#                               instant query (design D11 item 10): interval variables by 5m,
#                               *_ms by 300000, $__range_s by 300, every other variable by .*

# shellcheck disable=SC2034 # used by the scripts that source this file
{
  OBS_ROOT="${OSS_OBSERVABILITY_ROOT:-$ROOT}"
  OBS_DIR="$OBS_ROOT/platform/observability"
  OBS_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
  OBS_NS=openchoreo-observability-plane
  OBS_GRAFANA_NS=monitoring
  OBS_MODULE_RELEASE=observability-metrics-prometheus
  OBS_GRAFANA_RELEASE=grafana
  OBS_PROMETHEUS_NAME=openchoreo-observability
  OBS_PROMETHEUS_SERVICE=openchoreo-observability-prometheus
  OBS_PROMETHEUS_PORT=9091
  OBS_PROMETHEUS_URL="http://$OBS_PROMETHEUS_SERVICE.$OBS_NS.svc.cluster.local:$OBS_PROMETHEUS_PORT"
  OBS_PROMETHEUS_PROXY="/api/v1/namespaces/$OBS_NS/services/http:$OBS_PROMETHEUS_SERVICE:$OBS_PROMETHEUS_PORT/proxy"
  OBS_GRAFANA_PROXY="/api/v1/namespaces/$OBS_GRAFANA_NS/services/http:grafana:80/proxy"
  OBS_GRAFANA_SECRET=grafana-admin
  OBS_STATEFULSETS=(prometheus-openchoreo-observability alertmanager-openchoreo-observability)
  OBS_MODULE_DEPLOYMENTS=(prometheus-operator kube-state-metrics)
  OBS_ADAPTER=metrics-adapter-prometheus
  OBS_LAYER_SELECTORS=(
    "$OBS_NS app.kubernetes.io/instance in ($OBS_MODULE_RELEASE)"
    "$OBS_NS app.kubernetes.io/managed-by=prometheus-operator,app.kubernetes.io/instance=$OBS_PROMETHEUS_NAME"
    "$OBS_NS app=$OBS_ADAPTER"
    "$OBS_GRAFANA_NS app.kubernetes.io/instance in ($OBS_GRAFANA_RELEASE)"
  )
}

obs_registry() {
  local column=$1
  # shellcheck source=scripts/lib/ports.sh
  source "$ROOT/scripts/lib/ports.sh"
  ports_load || return 1
  ports_field grafana "$column"
}

obs_fetch_chart() {
  local which=$1 repo version sha name archive tmp out
  case "$which" in
    module) repo=$OBSERVABILITY_METRICS_CHART version=$OBSERVABILITY_METRICS_VERSION sha=$OBSERVABILITY_METRICS_CHART_SHA256 ;;
    grafana) repo=$GRAFANA_CHART version=$GRAFANA_CHART_VERSION sha=$GRAFANA_CHART_SHA256 ;;
    *) die "obs_fetch_chart: unknown chart '$which' (module or grafana)" ;;
  esac
  name="${repo##*/}"
  archive="$OBS_CHART_CACHE/$name-$version.tgz"
  if [[ ! -f "$archive" ]]; then
    mkdir -p "$OBS_CHART_CACHE"
    tmp="$(mktemp -d "$OBS_CHART_CACHE/.pull.XXXXXX")"
    if ! out="$(helm pull "$repo" --version "$version" --destination "$tmp" 2>&1)"; then
      rm -rf "$tmp"
      die "cannot pull chart $repo $version: ${out%%$'\n'*}"
    fi
    if [[ ! -f "$tmp/$name-$version.tgz" ]]; then
      rm -rf "$tmp"
      die "helm pull of $repo $version did not write $name-$version.tgz"
    fi
    mv "$tmp/$name-$version.tgz" "$archive"
    rm -rf "$tmp"
  fi
  if ! printf '%s  %s\n' "$sha" "$archive" | sha256sum -c --quiet --status -; then
    out="$(sha256sum "$archive" | cut -d' ' -f1)"
    rm -f "$archive"
    die "checksum mismatch for chart $name $version: expected $sha, got $out (the archive was deleted; nothing was installed)"
  fi
  printf '%s\n' "$archive"
}

obs_module_args() {
  OBS_MODULE_ARGS=(--namespace "$OBS_NS" --values "$OBS_DIR/metrics-values.yaml")
}

obs_grafana_args() {
  local node workstation
  node="$(obs_registry node)" || die "the port registry has no grafana row"
  workstation="$(obs_registry workstation)" || die "the port registry has no grafana row"
  OBS_GRAFANA_ARGS=(--namespace "$OBS_GRAFANA_NS" --values "$OBS_DIR/grafana-values.yaml"
    --set "service.nodePort=$node"
    --set-string "grafana\\.ini.server.root_url=http://localhost:$workstation"
    --set-string "image.tag=${GRAFANA_VERSION}-distroless"
    --set-string "image.sha=${GRAFANA_IMAGE_DIGEST#sha256:}"
    --set-string "sidecar.image.tag=$GRAFANA_SIDECAR_VERSION"
    --set-string "sidecar.image.sha=${GRAFANA_SIDECAR_IMAGE_DIGEST#sha256:}")
}

render_module() {
  local archive
  archive="$(obs_fetch_chart module)" || return 1
  obs_module_args
  helm template "$OBS_MODULE_RELEASE" "$archive" "${OBS_MODULE_ARGS[@]}" "$@"
}

render_grafana() {
  local archive
  archive="$(obs_fetch_chart grafana)" || return 1
  obs_grafana_args
  helm template "$OBS_GRAFANA_RELEASE" "$archive" "${OBS_GRAFANA_ARGS[@]}" "$@"
}

obs_layer_pods() {
  local entry ns selector out all="[]"
  for entry in "${OBS_LAYER_SELECTORS[@]}"; do
    ns="${entry%% *}"
    selector="${entry#* }"
    out="$(kubectl -n "$ns" get pods -l "$selector" -o json)" || return 1
    all="$(jq -c --argjson all "$all" '$all + .items | unique_by(.metadata.uid)' <<<"$out")" || return 1
  done
  printf '%s\n' "$all"
}

obs_grafana_url() {
  local port
  port="$(obs_registry server)" || return 1
  printf 'http://127.0.0.1:%s\n' "$port"
}

obs_grafana_credentials() {
  OBS_GRAFANA_USER="$(secret_value "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET" admin-user)" || return 1
  OBS_GRAFANA_PASSWORD="$(secret_value "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET" admin-password)" || return 1
}

obs_grafana_curl() {
  local path=$1 base
  shift
  base="$(obs_grafana_url)" || return 1
  if [[ -z "${OBS_GRAFANA_PASSWORD:-}" ]]; then
    obs_grafana_credentials || return 1
  fi
  # printf is a builtin: the credentials reach curl only through the pipe.
  printf 'user = "%s:%s"\n' "$OBS_GRAFANA_USER" "$OBS_GRAFANA_PASSWORD" |
    curl -sS --max-time 20 --config - -w '\n%{http_code}\n' "$@" "$base$path"
}

# shellcheck disable=SC2016 # jq program
OBS_TARGETS_JQ='
  def var_name: sub("^\\$\\{?"; "") | sub("(:[^}]*)?\\}$"; "");
  ([.templating.list[]? | select(.type == "datasource") | {key: .name, value: (.query // "prometheus")}] | from_entries) as $dsvars
  | [.templating.list[]? | select(.type == "interval") | .name] as $ivars
  | def ds_type($ds):
      if $ds == null then "prometheus"
      elif ($ds | type) == "object" then
        if ($ds.type // null) != null then $ds.type
        elif (($ds.uid // "") | test("^\\$")) then ($dsvars[$ds.uid | var_name] // "prometheus")
        else "prometheus" end
      elif ($ds | type) == "string" then
        if ($ds | test("^\\$")) then ($dsvars[$ds | var_name] // "prometheus")
        elif ($ds | ascii_downcase | test("prometheus")) then "prometheus"
        else ($ds | ascii_downcase) end
      else "prometheus" end;
    def lint_subst:
      reduce $ivars[] as $n (.; gsub("\\$\\{" + $n + "(:[^}]*)?\\}|\\$" + $n + "\\b"; "5m"))
      | gsub("\\$\\{?__(interval_ms|range_ms)\\}?"; "300000")
      | gsub("\\$\\{?__range_s\\}?"; "300")
      | gsub("\\$\\{?__(rate_interval|interval|range)\\}?"; "5m")
      | gsub("\\$\\{[A-Za-z0-9_]+(:[^}]*)?\\}"; ".*")
      | gsub("\\$[A-Za-z_][A-Za-z0-9_]*"; ".*");
    .uid as $uid | .title as $title
    | [.panels[]? | ., (.panels[]? // empty)] | .[] | select(.targets != null) | . as $p
    | .targets[] | select((.expr // "") != "")
    | {uid: $uid, dashboard: $title, panel: ($p.title // ""), type: ds_type(.datasource // $p.datasource),
       expr: (.expr | lint_subst)}'

obs_dashboard_targets() {
  jq -c "$OBS_TARGETS_JQ"
}

# The promtool test generator (design D12 item 8). Inputs: $checks (promql-checks.yaml as JSON),
# $dash (the workload dashboard), and the cases file as JSON on stdin. Output: a promtool test
# file (JSON) whose expressions are the shipped ones: check queries with their parameters filled
# (the case's params over the file's), and panel expressions with $environment and $team from the
# case's vars and $namespace (All) as the alternation of the matching namespaces in the case's
# kube_namespace_labels series, as Grafana fills them.
# Expectation kinds: value (one sample without labels; "none" for no data), series (count of
# series), within (every series' namespace carries that environment), same_as (equal to a check).
# shellcheck disable=SC2016 # jq program
OBS_CASES_JQ='
  def labels: (capture("\\{(?<l>.*)\\}").l // "") | [scan("([a-zA-Z_][a-zA-Z0-9_]*)=\"([^\"]*)\"") | {(.[0]): .[1]}] | add // {};
  def metric: capture("^(?<m>[a-zA-Z_:][a-zA-Z0-9_:]*)").m;
  def fullmatch($re): test("^(?:" + $re + ")$");
  def check_expr($name; $params):
    ([$checks.sets[][] | select(.name == $name)] | if length == 1 then .[0] else error("cases: unknown check " + $name) end) as $c
    | ($checks.params + $params) as $p
    | reduce ($p | to_entries[] | select(.value != null)) as $e ($c.query; gsub("\\{\\{" + $e.key + "\\}\\}"; ($e.value | tostring)))
    | if test("\\{\\{") then error("cases: check " + $name + " needs a parameter the case does not give") else . end;
  def panel_expr($title; $vars; $series):
    ([$dash.panels[] | select(.title == $title)] | if length == 1 then .[0].targets[0].expr else error("cases: unknown panel " + $title) end) as $e
    | ([$series[] | .series | select(metric == "kube_namespace_labels") | labels
        | select((.label_openchoreo_dev_environment // "") | fullmatch($vars.environment // ".*"))
        | select((.label_oss_platform_dev_team // "") | fullmatch($vars.team // ".*"))
        | .namespace] | unique) as $ns
    | $e | gsub("\\$__rate_interval"; "5m") | gsub("\\$environment"; $vars.environment // ".*")
    | gsub("\\$team"; $vars.team // ".*") | gsub("\\$namespace"; "(" + ($ns | join("|")) + ")");
  def sample($v): [{labels: "{}", value: $v}];
  {rule_files: [], evaluation_interval: "1m", tests: [.cases[] | . as $case | {
    name: $case.name, interval: "1m",
    input_series: [$case.series[] | {series, values: (.values // "1x20")}],
    promql_expr_test: [$case.expect[] as $x
      | (if $x.check then check_expr($x.check; $case.params // {})
         else panel_expr($x.panel; $case.vars // {}; $case.series) end) as $e
      | ("# " + $case.name + ": " + ($x.check // ("panel " + $x.panel)) + "\n") as $label
      | {eval_time: ($case.eval_time // "10m")} + (
        if $x | has("value") then
          if $x.value == "none" then {expr: ($label + $e), exp_samples: []}
          else {expr: ($label + $e), exp_samples: sample($x.value)} end
        elif $x | has("series") then {expr: ($label + "count(" + $e + ")"), exp_samples: sample($x.series)}
        elif $x | has("within") then
          {expr: ($label + "(" + $e + ") unless on (namespace) kube_namespace_labels{label_openchoreo_dev_environment=\"" + $x.within + "\"}"), exp_samples: []}
        elif $x | has("same_as") then
          {expr: ($label + "(" + $e + ") == bool on () (" + check_expr($x.same_as; $case.params // {}) + ")"), exp_samples: sample(1)}
        else error("cases: " + $case.name + ": an expectation needs value, series, within or same_as") end)]
  }]}'

# obs_promtool_tests <cases.yaml> <promql-checks.yaml> <workload dashboard>: print the test file
obs_promtool_tests() {
  local checks dash
  checks="$(yq -o=json '.' "$2")" || return 1
  dash="$(cat "$3")" || return 1
  yq -o=json '.' "$1" | jq --argjson checks "$checks" --argjson dash "$dash" "$OBS_CASES_JQ"
}
