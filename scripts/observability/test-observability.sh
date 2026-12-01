#!/usr/bin/env bash
# Prove the observability layer's behaviour on the live cluster with throwaway objects (design D11
# of add-observability). Unlike verify-observability it changes the cluster: it creates the
# namespace obs-selftest and a self-test dashboard ConfigMap in monitoring, re-runs the install and
# restarts Grafana, and a trap removes the throwaway objects however it ends.
#
# Steps, in this order (one PASS or FAIL line each):
#   default-password-refused      one GET /api/user as admin:admin answers 401; it is the run's only
#                                 failed login, and the last step's restart clears it
#   provisioned-dashboard-read-only
#                                 saving osp-workload-pods through the API is refused with a 4xx
#                                 and its stored version is unchanged
#   dashboard-loader              a labelled ConfigMap in monitoring is loaded into folder Selftest
#                                 within 90 s and removed within 90 s of deletion; the same
#                                 ConfigMap in obs-selftest is still not loaded after 90 s
#   scrape-access                 an unlabelled PodMonitor in obs-selftest is selected, its target
#                                 behind a deny-all policy reports up 0 and fails the platform set's
#                                 scrape-targets-down; the scrape-access template brings it to 1
#                                 within 120 s and the platform set passes
#   other-namespace-refused       a pod in obs-selftest cannot reach Prometheus (ends Failed)
#   team-visibility               the teams set passes for team=obs-selftest
#   idempotent-install            a second install replaces or restarts no long-running pod of the
#                                 layer and keeps the Grafana admin Secret
#   provisioning-after-restart    after the Grafana pod is deleted, the same data source and
#                                 dashboards are back within 180 s and the Secret's password logs in
#
# Usage: scripts/observability/test-observability.sh
# Environment: OBS_SELFTEST_SECONDS (replaces every wait, for tests), PROMQL_VIA, OBS_INSTALL (the
#   install script the idempotency step re-runs; tests replace it)
# Exit codes: 0 every step passed; 1 a step failed, or no cluster.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

NS=obs-selftest
TEAM_LABEL=oss-platform.dev/team
UID_SELFTEST=obs-selftest
PROMQL="$ROOT/scripts/observability/promql.sh"
INSTALL="${OBS_INSTALL:-$ROOT/scripts/observability/install-observability.sh}"

wait_s() {
  printf '%s' "${OBS_SELFTEST_SECONDS:-$1}"
}

cleanup() {
  kubectl -n "$OBS_GRAFANA_NS" delete configmap "$UID_SELFTEST" --ignore-not-found >/dev/null 2>&1 || true
  kubectl delete namespace "$NS" --ignore-not-found --wait=true --timeout=120s >/dev/null 2>&1 || true
}

# status_of <path>: the HTTP status of an authenticated GET
status_of() {
  local out
  out="$(obs_grafana_curl "$1" -o /dev/null 2>/dev/null)" || out="000"
  printf '%s' "${out##*$'\n'}"
}

# until_status <path> <status> <seconds>: poll until the GET answers that status
until_status() {
  local deadline=$((SECONDS + $3))
  while [[ "$(status_of "$1")" != "$2" ]]; do
    ((SECONDS < deadline)) || return 1
    sleep "$KUBE_POLL_INTERVAL"
  done
}

# selftest_configmap <namespace>: the self-test dashboard as a labelled ConfigMap
selftest_configmap() {
  cat <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: $UID_SELFTEST
  namespace: $1
  labels:
    grafana_dashboard: "1"
    app.kubernetes.io/managed-by: oss-platform
  annotations:
    grafana_folder: Selftest
data:
  obs-selftest.json: '{"uid": "$UID_SELFTEST", "title": "Observability self-test", "schemaVersion": 41, "panels": []}'
EOF
}

# up_value: the value of up for the self-test target, empty while there is none
up_value() {
  "$PROMQL" query --via "${PROMQL_VIA:-grafana}" "up{job=\"$NS/$NS\"}" 2>/dev/null | head -n 1 | cut -f2
}

step_default_password_refused() {
  local base status
  base="$(obs_grafana_url)" || return 1
  # The only failed login of the run; provisioning-after-restart deletes the pod, which clears it.
  status="$(printf 'user = "admin:admin"\n' | curl -sS --max-time 20 --config - -o /dev/null -w '%{http_code}' "$base/api/user" 2>/dev/null)" || status="no answer"
  [[ "$status" == 401 ]] || { printf 'admin:admin got HTTP %s from /api/user, not 401\n' "$status"; return 1; }
}

step_provisioned_dashboard_read_only() {
  local out model before after status
  out="$(obs_grafana_curl /api/dashboards/uid/osp-workload-pods)" || return 1
  [[ "${out##*$'\n'}" == 200 ]] || { printf 'osp-workload-pods answered HTTP %s\n' "${out##*$'\n'}"; return 1; }
  model="${out%$'\n'*}"
  before="$(jq -r '.dashboard.version' <<<"$model")"
  out="$(jq -c '{dashboard: .dashboard, overwrite: true, message: "self-test: must be refused"}' <<<"$model" |
    obs_grafana_curl /api/dashboards/db -X POST -H 'Content-Type: application/json' --data-binary @/dev/fd/3 3<&0 </dev/null)" || out=$'\n'"000"
  status="${out##*$'\n'}"
  [[ "$status" =~ ^4[0-9][0-9]$ ]] || { printf 'saving a provisioned dashboard answered HTTP %s, not 4xx\n' "$status"; return 1; }
  out="$(obs_grafana_curl /api/dashboards/uid/osp-workload-pods)" || return 1
  after="$(jq -r '.dashboard.version' <<<"${out%$'\n'*}")"
  [[ "$after" == "$before" ]] || { printf 'the stored version changed from %s to %s\n' "$before" "$after"; return 1; }
}

step_dashboard_loader() {
  local out folder start
  selftest_configmap "$NS" | kubectl apply -f - >/dev/null || return 1
  start=$SECONDS
  selftest_configmap "$OBS_GRAFANA_NS" | kubectl apply -f - >/dev/null || return 1
  until_status "/api/dashboards/uid/$UID_SELFTEST" 200 "$(wait_s 90)" ||
    { printf 'the ConfigMap in %s was not loaded within %ss\n' "$OBS_GRAFANA_NS" "$(wait_s 90)"; return 1; }
  out="$(obs_grafana_curl "/api/dashboards/uid/$UID_SELFTEST")" || return 1
  folder="$(jq -r '.meta.folderTitle' <<<"${out%$'\n'*}")"
  [[ "$folder" == Selftest ]] || { printf 'the self-test dashboard is in folder %s, not Selftest\n' "$folder"; return 1; }
  kubectl -n "$OBS_GRAFANA_NS" delete configmap "$UID_SELFTEST" >/dev/null || return 1
  until_status "/api/dashboards/uid/$UID_SELFTEST" 404 "$(wait_s 90)" ||
    { printf 'the dashboard was still there %ss after its ConfigMap was deleted\n' "$(wait_s 90)"; return 1; }
  while ((SECONDS - start < $(wait_s 90))); do sleep "$KUBE_POLL_INTERVAL"; done
  [[ "$(status_of "/api/dashboards/uid/$UID_SELFTEST")" == 404 ]] ||
    { printf 'a labelled ConfigMap in %s was loaded; only %s and falco-system may ship dashboards\n' "$NS" "$OBS_GRAFANA_NS"; return 1; }
}

step_scrape_access() {
  local deadline value out status=0
  kubectl apply -f - >/dev/null <<EOF || return 1
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: deny-all-ingress, namespace: $NS}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: v1
kind: Pod
metadata:
  name: $NS
  namespace: $NS
  labels: {openchoreo.dev/component: $NS}
spec:
  securityContext: {runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: podinfo
      image: $PROBE_IMAGE
      ports: [{name: http, containerPort: 9898}]
      resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {memory: 64Mi}}
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
---
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata: {name: $NS, namespace: $NS}
spec:
  selector: {matchLabels: {openchoreo.dev/component: $NS}}
  podMetricsEndpoints: [{port: http, path: /metrics, interval: 10s}]
EOF
  kubectl -n "$NS" wait --for=condition=Ready "pod/$NS" --timeout="$(wait_s 120)s" >/dev/null ||
    { printf 'pod %s/%s did not become Ready\n' "$NS" "$NS"; return 1; }
  deadline=$((SECONDS + $(wait_s 120)))
  until [[ "$(up_value)" == 0 ]]; do
    ((SECONDS < deadline)) || { printf 'no target with job %s/%s and up 0 within %ss (was the unlabelled PodMonitor selected?)\n' "$NS" "$NS" "$(wait_s 120)"; return 1; }
    sleep "$KUBE_POLL_INTERVAL"
  done
  out="$(OBS_WINDOW=20 "$PROMQL" check --via "${PROMQL_VIA:-grafana}" platform 2>&1)" || status=$?
  if ((status != 1)) || ! grep -q '^FAIL  scrape-targets-down' <<<"$out"; then
    printf 'the platform set did not fail on scrape-targets-down while the target was blocked (exit %s)\n' "$status"
    return 1
  fi
  kubectl -n "$NS" apply -f "$OBS_DIR/scrape-access-networkpolicy.yaml" >/dev/null || return 1
  deadline=$((SECONDS + $(wait_s 120)))
  until [[ "$(up_value)" == 1 ]]; do
    value="$(up_value)"
    ((SECONDS < deadline)) || { printf 'the target stayed at up %s for %ss after the scrape-access policy\n' "${value:-none}" "$(wait_s 120)"; return 1; }
    sleep "$KUBE_POLL_INTERVAL"
  done
  out="$("$PROMQL" check --via "${PROMQL_VIA:-grafana}" platform 2>&1)" || {
    printf 'the platform set still fails after the scrape-access policy:\n%s\n' "$out"
    return 1
  }
}

step_other_namespace_refused() {
  local deadline phase
  kubectl -n "$NS" delete pod "$NS-curl" --ignore-not-found >/dev/null
  kubectl apply -f - >/dev/null <<EOF || return 1
apiVersion: v1
kind: Pod
metadata: {name: $NS-curl, namespace: $NS}
spec:
  restartPolicy: Never
  securityContext: {runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: curl
      image: $PROBE_IMAGE
      command: [curl, -sS, -m, "5", "$OBS_PROMETHEUS_URL/-/ready"]
      resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 32Mi}}
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
EOF
  deadline=$((SECONDS + $(wait_s 90)))
  while :; do
    phase="$(kubectl -n "$NS" get pod "$NS-curl" -o 'jsonpath={.status.phase}' 2>/dev/null)" || phase=""
    case "$phase" in
      Failed) return 0 ;;
      Succeeded) printf 'a pod in %s reached Prometheus; only %s, %s and argo-rollouts may\n' "$NS" "$OBS_NS" "$OBS_GRAFANA_NS"; return 1 ;;
    esac
    ((SECONDS < deadline)) || { printf 'the probe pod is still %s after %ss\n' "${phase:-missing}" "$(wait_s 90)"; return 1; }
    sleep "$KUBE_POLL_INTERVAL"
  done
}

step_team_visibility() {
  local out
  out="$("$PROMQL" check --via "${PROMQL_VIA:-grafana}" teams "team=$NS" 2>&1)" || {
    printf '%s\n' "$out"
    return 1
  }
}

# long_running: "<namespace>/<name> <uid> <restarts>" for the layer's pods owned by a ReplicaSet
# or StatefulSet (the certificate Jobs re-run on every upgrade and are left out)
long_running() {
  obs_layer_pods | jq -r '.[] | select([.metadata.ownerReferences[]?.kind] | any(. == "ReplicaSet" or . == "StatefulSet"))
    | select(.metadata.deletionTimestamp == null)
    | "\(.metadata.namespace)/\(.metadata.name) \(.metadata.uid) \([.status.containerStatuses[]?.restartCount] | add // 0)"' | sort
}

step_idempotent_install() {
  local before after secret_before secret_after out
  before="$(long_running)" || return 1
  secret_before="$(kubectl -n "$OBS_GRAFANA_NS" get secret "$OBS_GRAFANA_SECRET" -o 'jsonpath={.metadata.resourceVersion}')" || return 1
  out="$(VERIFY_ROWS='' "$INSTALL" 2>&1)" || {
    printf 'the second install failed:\n%s\n' "$out"
    return 1
  }
  after="$(long_running)" || return 1
  secret_after="$(kubectl -n "$OBS_GRAFANA_NS" get secret "$OBS_GRAFANA_SECRET" -o 'jsonpath={.metadata.resourceVersion}')" || return 1
  [[ "$secret_after" == "$secret_before" ]] || { printf 'the Secret changed (resourceVersion %s to %s)\n' "$secret_before" "$secret_after"; return 1; }
  [[ "$after" == "$before" ]] || {
    printf 'long-running pods were replaced or restarted:\n%s\n' "$(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") || true)"
    return 1
  }
}

step_provisioning_after_restart() {
  local deadline search sources
  kubectl -n "$OBS_GRAFANA_NS" delete pod -l app.kubernetes.io/name=grafana --wait=true --timeout=120s >/dev/null || return 1
  deadline=$((SECONDS + $(wait_s 180)))
  while :; do
    sources="$(obs_grafana_curl /api/datasources 2>/dev/null)" || sources=""
    search="$(obs_grafana_curl '/api/search?type=dash-db' 2>/dev/null)" || search=""
    if [[ "${sources##*$'\n'}" == 200 && "${search##*$'\n'}" == 200 ]] &&
      [[ "$(jq -r '[.[].uid] | join(" ")' <<<"${sources%$'\n'*}")" == prometheus ]] &&
      jq -e '[.[].uid] | index("osp-workload-pods") and index("9zNpieqik")' >/dev/null <<<"${search%$'\n'*}"; then
      break
    fi
    ((SECONDS < deadline)) || { printf 'the data source and dashboards were not back within %ss of the restart\n' "$(wait_s 180)"; return 1; }
    sleep "$KUBE_POLL_INTERVAL"
  done
  [[ "$(status_of /api/user)" == 200 ]] || { printf 'the password in %s/%s no longer logs in\n' "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET"; return 1; }
}

main() {
  (($# == 0)) || die "usage: test-observability.sh"
  load_versions PROBE_IMAGE OBSERVABILITY_METRICS_CHART OBSERVABILITY_METRICS_VERSION OBSERVABILITY_METRICS_CHART_SHA256 \
    GRAFANA_CHART GRAFANA_CHART_VERSION GRAFANA_CHART_SHA256 GRAFANA_VERSION GRAFANA_IMAGE_DIGEST \
    GRAFANA_SIDECAR_VERSION GRAFANA_SIDECAR_IMAGE_DIGEST
  require_cmd kubectl helm jq yq curl
  require_cluster
  obs_grafana_credentials || die "cannot read $OBS_GRAFANA_NS/$OBS_GRAFANA_SECRET; run \`just install-observability\`"
  trap cleanup EXIT
  cleanup
  ensure_namespace "$NS"
  kubectl label namespace "$NS" "$TEAM_LABEL=$NS" --overwrite >/dev/null

  check default-password-refused step_default_password_refused
  check provisioned-dashboard-read-only step_provisioned_dashboard_read_only
  check dashboard-loader step_dashboard_loader
  check scrape-access step_scrape_access
  check other-namespace-refused step_other_namespace_refused
  check team-visibility step_team_visibility
  check idempotent-install step_idempotent_install
  check provisioning-after-restart step_provisioning_after_restart
  report_exit
}

main "$@"
