#!/usr/bin/env bash
# Verify the observability layer on the live cluster, read-only (design D11 of
# add-observability). One PASS, FAIL or SKIP line per item through the shared report helper (and
# a verification row per item when VERIFY_ROWS names a file); every item runs even after another
# fails. No request to Grafana ever carries a password other than the generated one, so this can
# never trigger Grafana's login lockout.
#
# Usage: scripts/observability/verify-observability.sh [item…]   (default: all, in this order)
# Items: module-release single-operator crds workloads-ready memory-limits grafana-health
#   grafana-login datasource dashboards dashboard-queries adapter objects-and-exposure
#   promql-platform guardrail-fit guardrail-audit
#   promql-platform runs `promql.sh check platform` through Grafana, or through the API server
#   when grafana-health or grafana-login failed (a note line says so). guardrail-audit is SKIP
#   when the Gatekeeper constraints API is missing.
# Environment: OBS_WINDOW (seconds; shortens the PromQL windows)
# Exit codes: 0 every item passed or was skipped; 1 an item failed, or no cluster.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

ITEMS=(module-release single-operator crds workloads-ready memory-limits grafana-health grafana-login
  datasource dashboards dashboard-queries adapter objects-and-exposure promql-platform guardrail-fit
  guardrail-audit)
OPERATOR_IMAGE='/prometheus-operator/prometheus-operator:'
GRAFANA_FAILED=""

# --- items ---------------------------------------------------------------------------------

item_module_release() {
  local releases ours others
  releases="$(helm list --all-namespaces -o json)" || { printf 'helm list failed\n'; return 1; }
  ours="$(jq -r --arg c "observability-metrics-prometheus-" '[.[] | select(.chart | startswith($c))] | map("\(.namespace)/\(.name) \(.chart) \(.status)") | join(", ")' <<<"$releases")"
  [[ "$ours" == "$OBS_NS/$OBS_MODULE_RELEASE observability-metrics-prometheus-$OBSERVABILITY_METRICS_VERSION deployed" ]] || {
    printf 'expected one deployed release %s/%s of chart observability-metrics-prometheus-%s, found: %s\n' \
      "$OBS_NS" "$OBS_MODULE_RELEASE" "$OBSERVABILITY_METRICS_VERSION" "${ours:-none}"
    return 1
  }
  others="$(jq -r '[.[] | select(.chart | test("^(kube-prometheus-stack|prometheus-operator)-")) | "\(.namespace)/\(.name) (\(.chart))"] | join(", ")' <<<"$releases")"
  [[ -z "$others" ]] || { printf 'a second Prometheus stack is installed: %s\n' "$others"; return 1; }
}

item_single_operator() {
  local deployments proms
  deployments="$(kubectl get deployments --all-namespaces -o json | jq -r --arg img "$OPERATOR_IMAGE" \
    '[.items[] | select([.spec.template.spec.containers[].image | select(contains($img))] | length > 0) | "\(.metadata.namespace)/\(.metadata.name)"] | join(" ")')" || return 1
  [[ "$deployments" == "$OBS_NS/prometheus-operator" ]] ||
    { printf 'expected one Prometheus Operator Deployment (%s/prometheus-operator), found: %s\n' "$OBS_NS" "${deployments:-none}"; return 1; }
  proms="$(kubectl get prometheuses.monitoring.coreos.com --all-namespaces -o json | jq -r '[.items[] | "\(.metadata.namespace)/\(.metadata.name)"] | join(" ")')" || return 1
  [[ "$proms" == "$OBS_NS/$OBS_PROMETHEUS_NAME" ]] ||
    { printf 'expected one Prometheus resource (%s/%s), found: %s\n' "$OBS_NS" "$OBS_PROMETHEUS_NAME" "${proms:-none}"; return 1; }
}

item_crds() {
  local image tag bad
  image="$(kubectl -n "$OBS_NS" get deployment prometheus-operator -o json | jq -r --arg img "$OPERATOR_IMAGE" \
    '.spec.template.spec.containers[] | select(.image | contains($img)) | .image')" || return 1
  tag="${image##*:}"
  tag="${tag%%@*}"
  tag="${tag#v}"
  bad="$(kubectl get crd -o json | jq -r --arg v "$tag" '[.items[] | select(.metadata.name | endswith(".monitoring.coreos.com"))] as $c
    | if ($c | length) == 0 then "no monitoring.coreos.com CRD"
      else ($c[] | select(([.status.conditions[]? | select(.type == "Established" and .status == "True")] | length) == 0
          or (.metadata.annotations["operator.prometheus.io/version"] // "") != $v)
        | "\(.metadata.name) (established: \([.status.conditions[]? | select(.type == "Established") | .status][0] // "no"), version \(.metadata.annotations["operator.prometheus.io/version"] // "none"))") end')" || return 1
  [[ -z "$bad" ]] || { printf 'CRDs not established or not at operator version %s: %s\n' "$tag" "${bad//$'\n'/, }"; return 1; }
}

item_workloads_ready() {
  local problems=() name ns got sts
  for entry in "$OBS_NS prometheus-operator" "$OBS_NS kube-state-metrics" "$OBS_NS $OBS_ADAPTER" "$OBS_GRAFANA_NS grafana"; do
    read -r ns name <<<"$entry"
    got="$(kubectl -n "$ns" get deployment "$name" -o 'jsonpath={.status.availableReplicas}/{.spec.replicas}' 2>/dev/null)" || got=""
    # Available is also true for a Deployment scaled to zero, so count the replicas
    [[ "$got" =~ ^([1-9][0-9]*)/([0-9]+)$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" ]] ||
      problems+=("deployment $ns/$name has ${got:-no} available replicas, not all of at least one")
  done
  for sts in "${OBS_STATEFULSETS[@]}"; do
    got="$(kubectl -n "$OBS_NS" get statefulset "$sts" -o 'jsonpath={.status.readyReplicas}/{.spec.replicas}' 2>/dev/null)" || got=""
    [[ "$got" =~ ^([1-9][0-9]*)/([0-9]+)$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" ]] ||
      problems+=("statefulset $OBS_NS/$sts is not ready (${got:-missing})")
    got="$(kubectl -n "$OBS_NS" get pvc "$sts-db-$sts-0" -o 'jsonpath={.status.phase}' 2>/dev/null)" || got=""
    [[ "$got" == Bound ]] || problems+=("claim $OBS_NS/$sts-db-$sts-0 is ${got:-missing}, not Bound")
  done
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

item_memory_limits() {
  local pods bad
  pods="$(obs_layer_pods)" || return 1
  [[ "$(jq length <<<"$pods")" -gt 0 ]] || { printf 'no pod of this layer is running\n'; return 1; }
  bad="$(jq -r '.[] | select(.status.phase == "Running" or .status.phase == "Pending") | . as $p
    | (.spec.containers + (.spec.initContainers // []))[]
    | select((.resources.requests.memory // null) == null or (.resources.limits.memory // null) == null)
    | "\($p.metadata.namespace)/\($p.metadata.name) container \(.name)"' <<<"$pods")"
  [[ -z "$bad" ]] || { printf 'containers without a memory request and limit: %s\n' "${bad//$'\n'/, }"; return 1; }
}

item_grafana_health() {
  local out
  out="$(kubectl get --raw "$OBS_GRAFANA_PROXY/api/health" 2>&1)" || { GRAFANA_FAILED=1; printf 'Grafana did not answer /api/health: %s\n' "${out%%$'\n'*}"; return 1; }
  [[ "$(jq -r '"\(.database) \(.version)"' <<<"$out" 2>/dev/null)" == "ok $GRAFANA_VERSION" ]] || {
    GRAFANA_FAILED=1
    printf '/api/health answered %s, not database ok and version %s\n' "$(jq -c . <<<"$out" 2>/dev/null || printf '%s' "$out")" "$GRAFANA_VERSION"
    return 1
  }
}

item_grafana_login() {
  local problems=() out status base env
  if ! obs_grafana_credentials; then
    GRAFANA_FAILED=1
    printf 'cannot read %s/%s\n' "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET"
    return 1
  fi
  ((${#OBS_GRAFANA_PASSWORD} >= 32)) || problems+=("the generated password has ${#OBS_GRAFANA_PASSWORD} characters, fewer than 32")
  [[ "$OBS_GRAFANA_PASSWORD" != admin ]] || problems+=("the admin password is the default 'admin'")
  env="$(kubectl -n "$OBS_GRAFANA_NS" get deployment grafana -o json 2>/dev/null | jq -r '.spec.template.spec.containers[] | select(.name == "grafana")
    | .env[]? | select(.name == "GF_SECURITY_ADMIN_PASSWORD") | "\(.valueFrom.secretKeyRef.name // "-")/\(.valueFrom.secretKeyRef.key // "-")"')" || env=""
  [[ "$env" == "$OBS_GRAFANA_SECRET/admin-password" ]] ||
    problems+=("Grafana does not take GF_SECURITY_ADMIN_PASSWORD from $OBS_GRAFANA_SECRET/admin-password (${env:-unset})")
  if out="$(obs_grafana_curl /api/user 2>&1)"; then
    status="${out##*$'\n'}"
    [[ "$status" == 200 ]] || problems+=("the generated password got HTTP $status from /api/user, not 200")
  else
    problems+=("Grafana did not answer /api/user: ${out%%$'\n'*}")
  fi
  base="$(obs_grafana_url)" || return 1
  status="$(curl -sS --max-time 20 -o /dev/null -w '%{http_code}' "$base/api/search" 2>/dev/null)" || status="no answer"
  [[ "$status" == 401 ]] || problems+=("anonymous /api/search got HTTP $status, not 401")
  if ((${#problems[@]} > 0)); then
    GRAFANA_FAILED=1
    printf '%s\n' "${problems[@]}"
    return 1
  fi
}

# grafana_json <path>: the body of an authenticated GET that answered 200
grafana_json() {
  local out
  out="$(obs_grafana_curl "$1" 2>&1)" || { printf 'Grafana did not answer %s\n' "$1"; return 1; }
  [[ "${out##*$'\n'}" == 200 ]] || { printf '%s answered HTTP %s\n' "$1" "${out##*$'\n'}"; return 1; }
  printf '%s\n' "${out%$'\n'*}"
}

item_datasource() {
  local list health
  list="$(grafana_json /api/datasources)" || { printf '%s\n' "$list"; return 1; }
  [[ "$(jq -r '[.[] | "\(.uid) \(.type) \(.isDefault) \(.readOnly) \(.url)"] | join(";")' <<<"$list")" == \
    "prometheus prometheus true true $OBS_PROMETHEUS_URL" ]] || {
    printf 'expected exactly one data source (uid prometheus, default, read-only, %s), found: %s\n' "$OBS_PROMETHEUS_URL" "$(jq -c '[.[] | {uid, type, isDefault, readOnly, url}]' <<<"$list")"
    return 1
  }
  health="$(grafana_json /api/datasources/uid/prometheus/health)" || { printf '%s\n' "$health"; return 1; }
  [[ "$(jq -r '.status' <<<"$health")" == OK ]] || { printf 'the data source is not healthy: %s\n' "$(jq -r '.message' <<<"$health")"; return 1; }
}

item_dashboards() {
  local search problems=() entry uid folder got
  search="$(grafana_json '/api/search?type=dash-db')" || { printf '%s\n' "$search"; return 1; }
  for entry in "osp-workload-pods Platform" "9zNpieqik Delivery"; do
    read -r uid folder <<<"$entry"
    got="$(jq -r --arg u "$uid" '[.[] | select(.uid == $u) | .folderTitle // "General"] | join(",")' <<<"$search")"
    [[ "$got" == "$folder" ]] || problems+=("dashboard $uid is ${got:+in folder $got}${got:-missing}, not in folder $folder")
  done
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

item_dashboard_queries() {
  local search uids uid model maps owner targets line expr enc out problems=() total=0
  search="$(grafana_json '/api/search?type=dash-db')" || { printf '%s\n' "$search"; return 1; }
  mapfile -t uids < <(jq -r '.[].uid' <<<"$search")
  # uid -> namespace of the labelled ConfigMap that ships it
  maps="$(kubectl get configmaps --all-namespaces -l grafana_dashboard=1 -o json | jq -c '[.items[] | .metadata.namespace as $ns
    | .data // {} | to_entries[] | (.value | try fromjson catch null) | select(. != null) | {key: (.uid // ""), value: $ns}] | from_entries')" || maps="{}"
  for uid in "${uids[@]}"; do
    model="$(grafana_json "/api/dashboards/uid/$uid")" || { problems+=("$model"); continue; }
    owner="$(jq -r --arg u "$uid" '.[$u] // "unknown"' <<<"$maps")"
    targets="$(jq -c '.dashboard' <<<"$model" | obs_dashboard_targets)" || { problems+=("dashboard $uid: cannot read its targets"); continue; }
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      [[ "$(jq -r .type <<<"$line")" == prometheus ]] || continue
      total=$((total + 1))
      expr="$(jq -r .expr <<<"$line")"
      enc="$(Q="$expr" yq -n -r 'strenv(Q) | @uri')"
      out="$(obs_grafana_curl "/api/datasources/proxy/uid/prometheus/api/v1/query?query=$enc" 2>&1)" || out=""
      if [[ "$(jq -r '.status // empty' <<<"${out%$'\n'*}" 2>/dev/null)" != success ]]; then
        problems+=("dashboard $uid, panel \"$(jq -r .panel <<<"$line")\" (ConfigMap in $owner): $(jq -r '.error // empty' <<<"${out%$'\n'*}" 2>/dev/null || true)")
      fi
    done <<<"$targets"
  done
  ((total > 0)) || problems+=("no Prometheus target found in ${#uids[@]} dashboards")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

item_adapter() {
  local got
  got="$(kubectl -n "$OBS_NS" get deployment "$OBS_ADAPTER" -o 'jsonpath={.status.availableReplicas}/{.spec.replicas}' 2>/dev/null)" || got=""
  [[ "$got" =~ ^([1-9][0-9]*)/([0-9]+)$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" ]] ||
    { printf 'deployment %s/%s has %s available replicas (its readiness probe checks Prometheus)\n' "$OBS_NS" "$OBS_ADAPTER" "${got:-no}"; return 1; }
}

item_objects_and_exposure() {
  local problems=() got node names name exposed kind
  kubectl -n "$OBS_NS" get networkpolicy allow-prometheus-api >/dev/null 2>&1 || problems+=("NetworkPolicy $OBS_NS/allow-prometheus-api is missing")
  kubectl -n "$OBS_GRAFANA_NS" get networkpolicy grafana-ingress >/dev/null 2>&1 || problems+=("NetworkPolicy $OBS_GRAFANA_NS/grafana-ingress is missing")
  kubectl -n "$OBS_GRAFANA_NS" get servicemonitor argo-rollouts >/dev/null 2>&1 || problems+=("ServiceMonitor $OBS_GRAFANA_NS/argo-rollouts is missing")
  node="$(obs_registry node)" || return 1
  got="$(kubectl -n "$OBS_GRAFANA_NS" get service grafana -o 'jsonpath={.spec.type} {.spec.ports[0].nodePort}' 2>/dev/null)" || got="missing"
  [[ "$got" == "NodePort $node" ]] || problems+=("Service $OBS_GRAFANA_NS/grafana is '$got', not 'NodePort $node'")
  names="$(helm get manifest "$OBS_MODULE_RELEASE" --namespace "$OBS_NS" 2>/dev/null | yq -N 'select(.kind == "Service") | .metadata.name')" || names=""
  [[ -n "$names" ]] || problems+=("cannot read the Services of release $OBS_MODULE_RELEASE")
  for name in $names prometheus-operated alertmanager-operated; do
    got="$(kubectl -n "$OBS_NS" get service "$name" -o 'jsonpath={.spec.type}' 2>/dev/null)" || continue
    [[ "$got" != NodePort && "$got" != LoadBalancer ]] || problems+=("Service $OBS_NS/$name is $got; Prometheus and Alertmanager are not published")
  done
  # Each kind on its own, so a lookup that fails is reported rather than read as "none found"
  for kind in ingresses.networking.k8s.io httproutes.gateway.networking.k8s.io; do
    exposed="$(kubectl -n "$OBS_GRAFANA_NS" get "$kind" -o name 2>&1)" ||
      { problems+=("cannot list $kind in $OBS_GRAFANA_NS: ${exposed%%$'\n'*}"); continue; }
    [[ -z "$exposed" ]] || problems+=("$OBS_GRAFANA_NS has other exposure: ${exposed//$'\n'/, }")
  done
  got="$(kubectl -n "$OBS_GRAFANA_NS" get services -o json 2>&1)" ||
    { problems+=("cannot list the Services in $OBS_GRAFANA_NS: ${got%%$'\n'*}"); got='{"items":[]}'; }
  exposed="$(jq -r '.items[] | select(.spec.type == "LoadBalancer") | "service/\(.metadata.name)"' <<<"$got" 2>&1)" ||
    { problems+=("cannot read the Services in $OBS_GRAFANA_NS: ${exposed%%$'\n'*}"); exposed=""; }
  [[ -z "$exposed" ]] || problems+=("$OBS_GRAFANA_NS has a LoadBalancer Service: ${exposed//$'\n'/, }")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

item_promql_platform() {
  local via=grafana out status=0
  if [[ -n "$GRAFANA_FAILED" ]]; then via=apiserver; fi
  out="$(VERIFY_ROWS='' "$ROOT/scripts/observability/promql.sh" check --via "$via" platform 2>&1)" || status=$?
  if ((status != 0)); then
    grep -E '^FAIL' <<<"$out" | sed "s/^/through $via: /" || printf 'through %s: %s\n' "$via" "${out%%$'\n'*}"
    printf '%s\n' "$out"
    return 1
  fi
}

item_guardrail_fit() {
  local problems=() ns got pods bad
  for ns in "$OBS_NS" "$OBS_GRAFANA_NS"; do
    got="$(kubectl get namespace "$ns" -o json | jq -r --arg l "$ENV_NAMESPACE_LABEL" '.metadata.labels[$l] // empty')" || got=""
    [[ -z "$got" ]] || problems+=("namespace $ns carries $ENV_NAMESPACE_LABEL=$got, so the guardrails police it")
  done
  pods="$(obs_layer_pods)" || return 1
  bad="$(jq -r '.[] | . as $p | (.spec.securityContext // {}) as $ps | (.spec.containers + (.spec.initContainers // []))[]
    | (.securityContext // {}) as $c
    | select(((($c.runAsNonRoot // $ps.runAsNonRoot // false) == true) or (($c.runAsUser // $ps.runAsUser // 0) > 0)) | not)
    | "\($p.metadata.namespace)/\($p.metadata.name) container \(.name)"' <<<"$pods")"
  [[ -z "$bad" ]] || problems+=("containers that may run as root: ${bad//$'\n'/, }")
  ((${#problems[@]} == 0)) || { printf '%s\n' "${problems[@]}"; return 1; }
}

# layer_objects: "<Kind>/<namespace>/<name>" for the layer's pods, their owners and every object
# of both Helm manifests
layer_objects() {
  local pods rs
  pods="$(obs_layer_pods)" || return 1
  jq -r '.[] | "Pod/\(.metadata.namespace)/\(.metadata.name)", (.metadata.ownerReferences[]? as $o | "\($o.kind)/\(.metadata.namespace)/\($o.name)")' <<<"$pods"
  for rs in $(jq -r '.[] | .metadata.namespace as $ns | .metadata.ownerReferences[]? | select(.kind == "ReplicaSet") | "\($ns)/\(.name)"' <<<"$pods"); do
    kubectl -n "${rs%%/*}" get replicaset "${rs#*/}" -o json 2>/dev/null |
      jq -r '.metadata.namespace as $ns | .metadata.ownerReferences[]? | "\(.kind)/\($ns)/\(.name)"' || true
  done
  helm get manifest "$OBS_MODULE_RELEASE" --namespace "$OBS_NS" 2>/dev/null |
    yq -N 'select(.kind != null) | .kind + "/" + (.metadata.namespace // "'"$OBS_NS"'") + "/" + .metadata.name' || true
  helm get manifest "$OBS_GRAFANA_RELEASE" --namespace "$OBS_GRAFANA_NS" 2>/dev/null |
    yq -N 'select(.kind != null) | .kind + "/" + (.metadata.namespace // "'"$OBS_GRAFANA_NS"'") + "/" + .metadata.name' || true
}

item_guardrail_audit() {
  local objects violations hits
  objects="$(layer_objects | sort -u | jq -R -s -c 'split("\n") | map(select(. != ""))')" || return 1
  violations="$(kubectl get constraints -o json 2>/dev/null)" || violations='{"items":[]}'
  hits="$(jq -r --argjson objs "$objects" '[.items[] | .metadata.name as $c | .status.violations[]?
    | "\(.kind)/\(.namespace // "")/\(.name)" as $k
    | select(($objs | index($k)) or ($objs | index("\(.kind)//\(.name)")))
    | "\($c): \($k): \(.message)"] | unique | .[]' <<<"$violations")"
  [[ -z "$hits" ]] || { printf 'Gatekeeper reports objects of this layer: %s\n' "${hits//$'\n'/; }"; return 1; }
}

main() {
  local selected=("$@") item
  ((${#selected[@]} > 0)) || selected=("${ITEMS[@]}")
  for item in "${selected[@]}"; do
    [[ " ${ITEMS[*]} " == *" $item "* ]] || die "unknown item '$item' (items: ${ITEMS[*]})"
  done
  load_versions OBSERVABILITY_METRICS_VERSION GRAFANA_VERSION
  require_cmd kubectl helm jq yq curl
  require_cluster
  # Read the generated credentials once; the items' subshells inherit them
  obs_grafana_credentials 2>/dev/null || true
  for item in "${selected[@]}"; do
    case "$item" in
      promql-platform)
        if [[ -n "$GRAFANA_FAILED" ]]; then
          printf 'NOTE promql-platform: through the API server, because grafana-health or grafana-login failed\n'
        fi
        check "$item" item_promql_platform
        ;;
      guardrail-audit)
        if [[ -z "$(kubectl api-resources --api-group=constraints.gatekeeper.sh -o name 2>/dev/null)" ]]; then
          skip_check "$item" "the Gatekeeper constraints API is not installed"
        else
          check "$item" item_guardrail_audit
        fi
        ;;
      grafana-health | grafana-login)
        # These set GRAFANA_FAILED, so they run in this shell rather than through check's subshell
        local out status=0
        out="$("item_${item//-/_}" 2>&1)" || status=$?
        if ((status != 0)); then GRAFANA_FAILED=1; fi
        check "$item" _replay "$status" "$out"
        ;;
      *) check "$item" "item_${item//-/_}" ;;
    esac
  done
  report_exit
}

# _replay <status> <output>: report a result that was computed earlier
_replay() {
  [[ -z "$2" ]] || printf '%s\n' "$2"
  return "$1"
}

main "$@"
