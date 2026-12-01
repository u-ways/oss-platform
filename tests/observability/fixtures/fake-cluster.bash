# shellcheck shell=bash
# A fake cluster with a healthy observability layer, for tests/observability (not a test: no .bats
# ending). The fake kubectl, helm and curl of fixture.bash's fake_cluster run
#   bash fake-cluster.bash <kubectl|helm|curl> <args…>
# FAKE_* variables break one thing at a time:
#   FAKE_EXTRA_RELEASE      a JSON release object added to `helm list -A`
#   FAKE_CRD_VERSION        the CRDs' operator.prometheus.io/version (default 0.94.1)
#   FAKE_MODULE_NODEPORT    the named module Service is NodePort
#   FAKE_GRAFANA_DOWN       Grafana's health and every Grafana request fail
#   FAKE_NO_LIMITS          the Prometheus pod's config-reloader has no resources
#   FAKE_LAYER_ROOT         a layer pod runs as root
#   FAKE_GATEKEEPER         absent: no constraints API; a JSON violation object: one violation
#   FAKE_EXTRA_DASHBOARD    a dashboard model JSON served (with a ConfigMap in falco-system)
#   FAKE_BAD_QUERY          a fixed string: queries containing it answer a parse error
#   FAKE_SECRET_MISSING     the Grafana admin Secret does not exist (install tests)
#   FAKE_NO_STS             a StatefulSet the operator never creates (its resource never reports
#                           Reconciled, as on a real cluster)
#   FAKE_PLANE              a ClusterObservabilityPlane exists (uninstall tests)
#   FAKE_LB_SERVICE         a Service of that name and type LoadBalancer in monitoring
#   FAKE_NO_HTTPROUTES      listing HTTPRoutes fails (no such resource type)
# The self-test's throwaway objects behave like a real cluster's, read from the calls so far in
# $CALLS: the obs-selftest dashboard answers 200 while its ConfigMap in monitoring exists; the
# obs-selftest target appears (up 0) once its pod is Ready, goes to up 1 once the scrape-access
# policy is applied, and is gone once the namespace is deleted; both probe pods end Failed; a pod
# outside the layer selectors restarts on every listing. These break one thing at a time:
#   FAKE_LOADER_ALL         the loader also loads the ConfigMap applied in obs-selftest
#   FAKE_SCRAPE_BLOCKED     the target stays at up 0 after the scrape-access policy
#   FAKE_PROBE_REACHED      prometheus or grafana: that probe pod ends Succeeded
#   FAKE_LAYER_POD_CHANGE   uid or restart: the Grafana pod is replaced, or its container
#                           restarts, between the first and the second listing
#   FAKE_TARGET_STAYS       the target stays after obs-selftest is deleted
# Every curl call also appends "stdin <first line>" to $CALLS when curl reads its config from
# stdin, so tests can order a login against other calls.

tool=$1
shift
ROOT_FIX="$REPO_ROOT/tests/observability/fixtures"
NS=openchoreo-observability-plane
SELFTEST_JOB='job="obs-selftest/obs-selftest"'

# last_call <ERE>: the line number in $CALLS of the last call that matches, 0 if none
last_call() {
  local n
  n="$(grep -nE -- "$1" "$CALLS" 2>/dev/null | tail -n 1 | cut -d: -f1)"
  printf '%s' "${n:-0}"
}

# count_calls <ERE>: how many calls in $CALLS match (this one included)
count_calls() {
  grep -cE -- "$1" "$CALLS" 2>/dev/null || true
}

# selftest_up: the self-test target's up value (none: no target)
selftest_up() {
  local ready opened deleted
  ready="$(last_call 'wait --for=condition=Ready pod/obs-selftest( |$)')"
  opened="$(last_call '-n obs-selftest apply -f .*/scrape-access-networkpolicy\.yaml$')"
  deleted="$(last_call 'delete namespace obs-selftest( |$)')"
  if ((ready == 0)) || { ((deleted > ready)) && [[ -z "${FAKE_TARGET_STAYS:-}" ]]; }; then
    echo none
  elif ((opened > ready)) && [[ -z "${FAKE_SCRAPE_BLOCKED:-}" ]]; then
    echo 1
  else
    echo 0
  fi
}

# selftest_dashboard: the obs-selftest dashboard while the loader would have it, else status 1
selftest_dashboard() {
  local applied deleted wrong
  applied="$(last_call '^kubectl -n monitoring apply -f -$')"
  deleted="$(last_call '^kubectl -n monitoring delete configmap obs-selftest( |$)')"
  wrong="$(last_call '^kubectl -n obs-selftest apply -f -$')"
  if ((applied > deleted)) || { [[ -n "${FAKE_LOADER_ALL:-}" ]] && ((wrong > 0)); }; then
    printf '{"dashboard":{"uid":"obs-selftest","title":"Observability self-test","version":1},"meta":{"folderTitle":"Selftest"}}\n'
  else
    return 1
  fi
}

json_pods() {
  local reloader='{"requests":{"memory":"32Mi"},"limits":{"memory":"64Mi"}}' user=1000 gf_uid=u-gf gf_restarts=0
  [[ -z "${FAKE_NO_LIMITS:-}" ]] || reloader='{}'
  [[ -z "${FAKE_LAYER_ROOT:-}" ]] || user=0
  if [[ "$1" == grafana && -n "${FAKE_LAYER_POD_CHANGE:-}" ]] &&
    (($(count_calls 'get pods -l app\.kubernetes\.io/instance in \(grafana\)') >= 2)); then
    case "$FAKE_LAYER_POD_CHANGE" in
      uid) gf_uid=u-gf-new ;;
      restart) gf_restarts=1 ;;
    esac
  fi
  case "$1" in
    module) printf '{"items":[{"metadata":{"uid":"u-op","name":"prometheus-operator-1","namespace":"%s","ownerReferences":[{"kind":"ReplicaSet","name":"prometheus-operator-rs"}]},"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":65534},"containers":[{"name":"kube-prometheus-stack","resources":{"requests":{"memory":"30Mi"},"limits":{"memory":"60Mi"}}}]},"status":{"phase":"Running","containerStatuses":[{"restartCount":0}]}}]}\n' "$NS" ;;
    operator) printf '{"items":[{"metadata":{"uid":"u-prom","name":"prometheus-openchoreo-observability-0","namespace":"%s","ownerReferences":[{"kind":"StatefulSet","name":"prometheus-openchoreo-observability"}]},"spec":{"securityContext":{"runAsUser":%s},"containers":[{"name":"prometheus","resources":{"requests":{"memory":"512Mi"},"limits":{"memory":"2Gi"}}},{"name":"config-reloader","resources":%s}]},"status":{"phase":"Running","containerStatuses":[{"restartCount":0},{"restartCount":0}]}}]}\n' "$NS" "$user" "$reloader" ;;
    adapter) printf '{"items":[{"metadata":{"uid":"u-ad","name":"metrics-adapter-prometheus-1","namespace":"%s","ownerReferences":[{"kind":"ReplicaSet","name":"metrics-adapter-prometheus-rs"}]},"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":10500},"containers":[{"name":"metrics-adapter-prometheus","resources":{"requests":{"memory":"64Mi"},"limits":{"memory":"128Mi"}}}]},"status":{"phase":"Running","containerStatuses":[{"restartCount":0}]}}]}\n' "$NS" ;;
    grafana) printf '{"items":[{"metadata":{"uid":"%s","name":"grafana-1","namespace":"monitoring","ownerReferences":[{"kind":"ReplicaSet","name":"grafana-rs"}]},"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":472},"containers":[{"name":"grafana","resources":{"requests":{"memory":"256Mi"},"limits":{"memory":"1Gi"}}},{"name":"grafana-sc-dashboard","resources":{"requests":{"memory":"64Mi"},"limits":{"memory":"128Mi"}}}]},"status":{"phase":"Running","containerStatuses":[{"restartCount":%s},{"restartCount":0}]}}]}\n' "$gf_uid" "$gf_restarts" ;;
    # Another layer's pod in the same namespace, restarted before every listing
    other) printf '{"items":[{"metadata":{"uid":"u-other","name":"opentelemetry-collector-1","namespace":"%s","ownerReferences":[{"kind":"ReplicaSet","name":"opentelemetry-collector-rs"}]},"spec":{"containers":[{"name":"collector"}]},"status":{"phase":"Running","containerStatuses":[{"restartCount":%s}]}}]}\n' \
      "$NS" "$(count_calls 'get pods')" ;;
  esac
}

dashboards_search() {
  local extra=""
  if [[ -n "${FAKE_EXTRA_DASHBOARD:-}" ]]; then
    extra=",$(jq -c '{uid, title, folderTitle: "Runtime"}' <<<"$FAKE_EXTRA_DASHBOARD")"
  fi
  printf '[{"uid":"osp-workload-pods","title":"Platform / Workload pods","folderTitle":"Platform"},{"uid":"9zNpieqik","title":"Argo Rollouts","folderTitle":"Delivery"}%s]\n' "$extra"
}

dashboard_model() {
  case "$1" in
    osp-workload-pods) jq -c '{dashboard: ., meta: {folderTitle: "Platform"}}' "$REPO_ROOT/platform/observability/dashboards/workload-pods.json" ;;
    9zNpieqik) jq -c '{dashboard: ., meta: {folderTitle: "Delivery"}}' "$REPO_ROOT/platform/observability/dashboards/argo-rollouts.json" ;;
    obs-selftest) selftest_dashboard ;;
    *)
      if [[ -n "${FAKE_EXTRA_DASHBOARD:-}" && "$1" == "$(jq -r .uid <<<"$FAKE_EXTRA_DASHBOARD")" ]]; then
        jq -c '{dashboard: ., meta: {folderTitle: "Runtime"}}' <<<"$FAKE_EXTRA_DASHBOARD"
      else
        return 1
      fi
      ;;
  esac
}

prom_answer() {
  local q=$1 decoded up
  decoded="${q//+/ }"
  decoded="$(printf '%b' "${decoded//%/\\x}")"
  if [[ -n "${FAKE_BAD_QUERY:-}" && "$decoded" == *"$FAKE_BAD_QUERY"* ]]; then
    printf '%s\n' "$decoded" >>"${QUERY_LOG:-/dev/null}"
    printf '400\n{"status":"error","errorType":"bad_data","error":"parse error in %s"}\n' "$FAKE_BAD_QUERY"
    return
  fi
  # The self-test target: its own up series, and the one target down while it is blocked
  if [[ "$decoded" == *"$SELFTEST_JOB"* || "$decoded" == *'up == 0'* ]]; then
    up="$(selftest_up)"
    if [[ "$decoded" == *"$SELFTEST_JOB"* ]]; then
      printf '%s\n' "$decoded" >>"${QUERY_LOG:-/dev/null}"
      if [[ "$up" == none ]]; then
        printf '200\n{"status":"success","data":{"resultType":"vector","result":[]}}\n'
      else
        printf '200\n{"status":"success","data":{"resultType":"vector","result":[{"metric":{"__name__":"up","job":"obs-selftest/obs-selftest"},"value":[1,"%s"]}]}}\n' "$up"
      fi
      return
    elif [[ "$up" == 0 ]]; then
      printf '%s\n' "$decoded" >>"${QUERY_LOG:-/dev/null}"
      printf '200\n{"status":"success","data":{"resultType":"vector","result":[{"metric":{},"value":[1,"1"]}]}}\n'
      return
    fi
  fi
  bash "$ROOT_FIX/prom-answer.bash" "$q"
}

do_kubectl() {
  local all="$*" out status body
  case "$all" in
    "config current-context") echo k3d-oss-platform ;;
    "get --raw /readyz"*) echo ok ;;
    "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
    "get namespace "*" -o json") printf '{"metadata":{"labels":{"kubernetes.io/metadata.name":"x"}}}\n' ;;
    "get namespace "*) exit 0 ;;
    *"get secret grafana-admin -o jsonpath={.metadata.resourceVersion}"*) echo 42 ;;
    *"get secret grafana-admin"*admin-user*) [[ -z "${FAKE_SECRET_MISSING:-}" ]] || exit 1; printf '%s' "$(printf admin | base64)" ;;
    *"get secret grafana-admin"*admin-password*) [[ -z "${FAKE_SECRET_MISSING:-}" ]] || exit 1; printf '%s' "$(printf '%s' "$OBS_TEST_PASSWORD" | base64 -w0)" ;;
    *"get secret grafana-admin"*) [[ -z "${FAKE_SECRET_MISSING:-}" ]] || { echo 'Error from server (NotFound)' >&2; exit 1; } ;;
    "create -f -") echo "secret/grafana-admin created" ;;
    "get --raw /api/v1/namespaces/monitoring/services/http:grafana:80/proxy/api/health"*)
      [[ -z "${FAKE_GRAFANA_DOWN:-}" ]] || { echo 'Error from server (ServiceUnavailable): no endpoints available for service "grafana"' >&2; exit 1; }
      printf '{"database":"ok","version":"13.3.2","commit":"x"}\n' ;;
    "get --raw /api/v1/namespaces/$NS/services/http:openchoreo-observability-prometheus:9091/proxy/api/v1/query?query="*)
      out="$(prom_answer "${3#*query=}")"
      status="$(head -n 1 <<<"$out")"
      body="$(tail -n +2 <<<"$out")"
      if [[ "$status" == 200 ]]; then printf '%s\n' "$body"; exit 0; fi
      if [[ " $all " == *" -v=8 "* ]]; then printf 'I0101 get.go:174] "Response Body" body=%s\n' "$(jq -R . <<<"$body")" >&2; fi
      echo "Error from server (BadRequest): the server rejected our request for an unknown reason" >&2
      exit 1 ;;
    "get deployments --all-namespaces -o json")
      printf '{"items":[{"metadata":{"namespace":"%s","name":"prometheus-operator"},"spec":{"template":{"spec":{"containers":[{"image":"quay.io/prometheus-operator/prometheus-operator:v0.94.1"}]}}}},{"metadata":{"namespace":"%s","name":"kube-state-metrics"},"spec":{"template":{"spec":{"containers":[{"image":"registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.20.0"}]}}}}]}\n' "$NS" "$NS" ;;
    "get prometheuses.monitoring.coreos.com --all-namespaces -o json")
      printf '{"items":[{"metadata":{"namespace":"%s","name":"openchoreo-observability"}}]}\n' "$NS" ;;
    "-n $NS get deployment prometheus-operator -o json")
      printf '{"spec":{"template":{"spec":{"containers":[{"image":"quay.io/prometheus-operator/prometheus-operator:v0.94.1"}]}}}}\n' ;;
    "get crd -o json")
      printf '{"items":[{"metadata":{"name":"prometheuses.monitoring.coreos.com","annotations":{"operator.prometheus.io/version":"%s"}},"status":{"conditions":[{"type":"Established","status":"True"}]}},{"metadata":{"name":"servicemonitors.monitoring.coreos.com","annotations":{"operator.prometheus.io/version":"%s"}},"status":{"conditions":[{"type":"Established","status":"True"}]}}]}\n' \
        "${FAKE_CRD_VERSION:-0.94.1}" "${FAKE_CRD_VERSION:-0.94.1}" ;;
    "get crd -o name") printf 'customresourcedefinition.apiextensions.k8s.io/prometheuses.monitoring.coreos.com\ncustomresourcedefinition.apiextensions.k8s.io/servicemonitors.monitoring.coreos.com\n' ;;
    *"get deployment "*"jsonpath={.status.conditions[?(@.type==\"Available\")].status}"*)
      if [[ -n "${FAKE_GRAFANA_DOWN:-}" && "$all" == *"monitoring get deployment grafana"* ]]; then echo False; else echo True; fi ;;
    *"get deployment "*"jsonpath={.status.availableReplicas}/{.spec.replicas}"*)
      if [[ -n "${FAKE_GRAFANA_DOWN:-}" && "$all" == *"monitoring get deployment grafana"* ]]; then echo /0; else echo 1/1; fi ;;
    "-n monitoring get deployment grafana -o json")
      printf '{"spec":{"template":{"spec":{"containers":[{"name":"grafana","env":[{"name":"GF_SECURITY_ADMIN_PASSWORD","valueFrom":{"secretKeyRef":{"name":"grafana-admin","key":"admin-password"}}}]}]}}}}\n' ;;
    *"get statefulset "*"-o jsonpath="*) echo 1/1 ;;
    *"get statefulset "*)
      if [[ -n "${FAKE_NO_STS:-}" && "$all" == *"statefulset $FAKE_NO_STS"* ]]; then exit 1; fi ;;
    *"get pvc "*) echo Bound ;;
    *"get prometheus openchoreo-observability -o json"* | *"get alertmanager openchoreo-observability -o json"*)
      # Like the real operator: no Reconciled condition while its StatefulSet does not exist
      if [[ -n "${FAKE_NO_STS:-}" && "$all" == *"get ${FAKE_NO_STS%%-*} openchoreo-observability"* ]]; then
        printf '{"metadata":{"generation":3},"status":{}}\n'
      else
        printf '{"metadata":{"generation":3},"status":{"conditions":[{"type":"Reconciled","status":"True","observedGeneration":3}]}}\n'
      fi ;;
    *"get pods -l app.kubernetes.io/instance in (observability-metrics-prometheus)"*) json_pods module ;;
    *"get pods -l app.kubernetes.io/managed-by=prometheus-operator,app.kubernetes.io/instance=openchoreo-observability"*) json_pods operator ;;
    *"get pods -l app=metrics-adapter-prometheus"*) json_pods adapter ;;
    *"get pods -l app.kubernetes.io/instance in (grafana)"*) json_pods grafana ;;
    *"get pods"*) json_pods other ;;
    "-n obs-selftest get pod obs-selftest-curl -o jsonpath={.status.phase}")
      if [[ "${FAKE_PROBE_REACHED:-}" == prometheus ]]; then echo Succeeded; else echo Failed; fi ;;
    "-n obs-selftest get pod obs-selftest-curl-grafana -o jsonpath={.status.phase}")
      if [[ "${FAKE_PROBE_REACHED:-}" == grafana ]]; then echo Succeeded; else echo Failed; fi ;;
    *"get replicaset "*) printf '{"metadata":{"namespace":"%s","ownerReferences":[{"kind":"Deployment","name":"owner"}]}}\n' "$NS" ;;
    "get configmaps --all-namespaces -l grafana_dashboard=1 -o json")
      jq -n -c --arg extra "${FAKE_EXTRA_DASHBOARD:-}" '{items: ([
        {metadata: {namespace: "monitoring"}, data: {"workload-pods.json": "{\"uid\": \"osp-workload-pods\"}"}},
        {metadata: {namespace: "monitoring"}, data: {"argo-rollouts.json": "{\"uid\": \"9zNpieqik\"}"}}]
        + (if $extra != "" then [{metadata: {namespace: "falco-system"}, data: {"x.json": $extra}}] else [] end))}' ;;
    *"get networkpolicy allow-prometheus-api"* | *"get networkpolicy grafana-ingress"* | *"get servicemonitor argo-rollouts"*) exit 0 ;;
    *"get service grafana -o jsonpath="*) echo "NodePort 30030" ;;
    *"get service "*"-o jsonpath={.spec.type}"*)
      if [[ -n "${FAKE_MODULE_NODEPORT:-}" && "$all" == *"service $FAKE_MODULE_NODEPORT "* ]]; then echo NodePort; else echo ClusterIP; fi ;;
    "-n monitoring get ingresses.networking.k8s.io -o name") exit 0 ;;
    "-n monitoring get httproutes.gateway.networking.k8s.io -o name")
      [[ -z "${FAKE_NO_HTTPROUTES:-}" ]] || { echo "error: the server doesn't have a resource type \"httproutes\"" >&2; exit 1; } ;;
    "-n monitoring get services -o json")
      jq -n -c --arg lb "${FAKE_LB_SERVICE:-}" '{items: ([{metadata: {name: "grafana"}, spec: {type: "NodePort"}}]
        + (if $lb != "" then [{metadata: {name: $lb}, spec: {type: "LoadBalancer"}}] else [] end))}' ;;
    "api-resources --api-group=constraints.gatekeeper.sh -o name")
      [[ "${FAKE_GATEKEEPER:-}" == absent ]] || echo k8srequiredlabels.constraints.gatekeeper.sh ;;
    "get constraints -o json")
      if [[ -n "${FAKE_GATEKEEPER:-}" && "$FAKE_GATEKEEPER" != absent ]]; then
        printf '{"items":[{"metadata":{"name":"root-prevention"},"status":{"violations":[%s]}}]}\n' "$FAKE_GATEKEEPER"
      else
        printf '{"items":[{"metadata":{"name":"root-prevention"},"status":{"violations":[{"kind":"Pod","namespace":"dp-x-production-1","name":"other","message":"root"}]}}]}\n'
      fi ;;
    *"get clusterobservabilityplanes.openchoreo.dev -o name"*)
      [[ -z "${FAKE_PLANE:-}" ]] || echo clusterobservabilityplane.openchoreo.dev/default ;;
    *"apply "*"-f -"* | *"delete "*"-f -"*) cat >/dev/null ;;
    *) exit 0 ;;
  esac
}

do_helm() {
  case "$1 ${2:-}" in
    "list --all-namespaces")
      jq -n -c --argjson extra "${FAKE_EXTRA_RELEASE:-null}" '[
        {name: "observability-metrics-prometheus", namespace: "openchoreo-observability-plane", chart: "observability-metrics-prometheus-0.8.0", status: "deployed"},
        {name: "grafana", namespace: "monitoring", chart: "grafana-14.6.1", status: "deployed"},
        {name: "openchoreo-observability-plane", namespace: "openchoreo-observability-plane", chart: "openchoreo-observability-plane-1.3.3", status: "deployed"}]
        + (if $extra then [$extra] else [] end)' ;;
    "get manifest")
      if [[ "$3" == observability-metrics-prometheus ]]; then
        printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: openchoreo-observability-prometheus\n  namespace: %s\n---\napiVersion: v1\nkind: Service\nmetadata:\n  name: kube-state-metrics\n  namespace: %s\n' "$NS" "$NS"
      else
        printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: grafana\n  namespace: monitoring\n'
      fi ;;
    *) exit 0 ;;
  esac
}

do_curl() {
  local url="${*: -1}" config="" anonymous=1 out
  if [[ " $* " == *" --config - "* ]]; then
    config="$(cat)"
    printf '%s\n' "$config" >>"$CURL_STDIN_LOG"
    printf 'stdin %s\n' "${config%%$'\n'*}" >>"$CALLS"
    anonymous=""
  fi
  if [[ -n "${FAKE_GRAFANA_DOWN:-}" ]]; then
    echo "curl: (7) Failed to connect to 127.0.0.1 port 3000" >&2
    exit 7
  fi
  local code=200 body='{}'
  if [[ -n "$anonymous" ]]; then
    code=401 body='{"message":"Unauthorized"}'
  elif [[ "$config" != "user = \"admin:$OBS_TEST_PASSWORD\"" ]]; then
    code=401 body='{"message":"invalid username or password"}'
  else
    case "$url" in
      */api/user) body='{"login":"admin"}' ;;
      */api/datasources) body="[{\"uid\":\"prometheus\",\"type\":\"prometheus\",\"isDefault\":true,\"readOnly\":true,\"url\":\"http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091\"}]" ;;
      */api/datasources/uid/prometheus/health) body='{"status":"OK","message":"Successfully queried the Prometheus API."}' ;;
      *"/api/search?type=dash-db") body="$(dashboards_search)" ;;
      */api/dashboards/uid/*) body="$(dashboard_model "${url##*/}")" || { code=404 body='{"message":"Dashboard not found"}'; } ;;
      */api/dashboards/db) code=400 body='{"message":"Cannot save provisioned dashboard"}' ;;
      *"/api/datasources/proxy/uid/prometheus/api/v1/query?query="*)
        out="$(prom_answer "${url#*query=}")"
        code="$(head -n 1 <<<"$out")"
        body="$(tail -n +2 <<<"$out")" ;;
      *) code=404 body='{"message":"Not found"}' ;;
    esac
  fi
  if [[ " $* " == *" -o /dev/null "* ]]; then
    if [[ " $* " == *" -w \n%{http_code}\n "* ]]; then printf '\n%s\n' "$code"; else printf '%s' "$code"; fi
  else
    printf '%s\n%s\n' "$body" "$code"
  fi
}

case "$tool" in
  kubectl) do_kubectl "$@" ;;
  helm) do_helm "$@" ;;
  curl) do_curl "$@" ;;
esac
