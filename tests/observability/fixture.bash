# shellcheck shell=bash
# Shared set-up for tests/observability (sourced after ../helpers by every test file there):
#
#   OBS_REAL_CHART_CACHE   the contributor's chart cache, read before common_setup moves HOME
#   OBS_TEST_PASSWORD      the fake cluster's Grafana admin password (32 characters)
#   obs_setup              common_setup, an instant poll interval and a kubeconfig for the
#                          fake cluster; $ANSWERS, $QUERY_LOG and $CURL_STDIN_LOG are empty
#   obs_charts_cached      true when both pinned chart archives are in OBS_REAL_CHART_CACHE;
#                          render tests skip otherwise (check-observability re-runs them warm)
#   answer <pattern> <answer>
#                          make the fake Prometheus answer queries that contain the pattern
#                          (see fixtures/prom-answer.bash)
#   fake_prometheus        fake kubectl and curl that serve the fake Prometheus through both
#                          transports: Grafana's data source proxy (credentials read from curl's
#                          stdin into $CURL_STDIN_LOG) and the API server proxy (a 400 shows
#                          its body only with -v=8, as kubectl does), and the Grafana Secret

OBS_REAL_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
# 32 characters, like a generated one, built at run time so no literal looks like a credential
OBS_TEST_PASSWORD="$(printf 'p%.0s' {1..32})"
export OBS_REAL_CHART_CACHE OBS_TEST_PASSWORD

obs_setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export ANSWERS="$BATS_TEST_TMPDIR/answers" QUERY_LOG="$BATS_TEST_TMPDIR/queries.log"
  export CURL_STDIN_LOG="$BATS_TEST_TMPDIR/curl-stdin.log"
  export PROM_ANSWER="$REPO_ROOT/tests/observability/fixtures/prom-answer.bash"
  : >"$ANSWERS"
  unset PROMQL_VIA PROMQL_FILE OBS_WINDOW OBS_INTERVAL OBS_PARAM_TEAM OSS_OBSERVABILITY_ROOT OSS_CHART_CACHE
}

obs_charts_cached() {
  [[ -f "$OBS_REAL_CHART_CACHE/observability-metrics-prometheus-0.8.0.tgz" &&
    -f "$OBS_REAL_CHART_CACHE/grafana-14.6.1.tgz" ]]
}

answer() {
  printf '%s\t%s\n' "$1" "$2" >>"$ANSWERS"
}

# The kubectl cases every fake cluster in these tests answers, as bash case branches
# shellcheck disable=SC2016
OBS_KUBECTL_COMMON='
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get secret grafana-admin"*admin-user*) printf "%s" "$(printf admin | base64)" ;;
  *"get secret grafana-admin"*admin-password*) printf "%s" "$(printf "%s" "$OBS_TEST_PASSWORD" | base64 -w0)" ;;
  "get --raw /api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/api/v1/query?query="*)
    out="$(bash "$PROM_ANSWER" "${3#*query=}")"
    status="$(head -n 1 <<<"$out")"
    body="$(tail -n +2 <<<"$out")"
    if [[ "$status" == 200 ]]; then printf "%s\n" "$body"; exit 0; fi
    if [[ " $* " == *" -v=8 "* ]]; then printf "I0101 get.go:174] \"Response Body\" body=%s\n" "$(jq -R . <<<"$body")" >&2; fi
    echo "Error from server (BadRequest): the server rejected our request for an unknown reason" >&2
    exit 1 ;;'

# shellcheck disable=SC2016
OBS_CURL_GRAFANA='
if [[ " $* " == *" --config - "* ]]; then cat >>"$CURL_STDIN_LOG"; fi
url="${*: -1}"
case "$url" in
  *"/api/datasources/proxy/uid/prometheus/api/v1/query?query="*)
    out="$(bash "$PROM_ANSWER" "${url#*query=}")"
    printf "%s\n%s\n" "$(tail -n +2 <<<"$out")" "$(head -n 1 <<<"$out")" ;;
  *) printf "{}\n404\n" ;;
esac'

fake_prometheus() {
  fake kubectl "case \"\$*\" in
$OBS_KUBECTL_COMMON
  *) exit 0 ;;
esac"
  fake curl "$OBS_CURL_GRAFANA"
}

# fake_cluster: kubectl, helm and curl answer like a cluster with a healthy observability layer
# (fixtures/fake-cluster.bash; FAKE_* variables there break one thing at a time)
fake_cluster() {
  local tool
  for tool in kubectl helm curl; do
    fake "$tool" "exec bash \"\$REPO_ROOT/tests/observability/fixtures/fake-cluster.bash\" $tool \"\$@\""
  done
}

# refute <command…>: fail the test when the command succeeds. A bare `! command` in a test does
# not fail it unless it is the last line; a function's status does, and `run !` would replace
# $output, which several tests read afterwards.
refute() {
  ! "$@"
}
