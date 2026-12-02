#!/usr/bin/env bats
# Tests for scripts/openchoreo/verify-openchoreo.sh. The script is sourced, so a test can
# replace checks or run one against fake kubectl, helm and curl.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  fake kubectl
  fake helm
  fake occ
}

drive() {
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/openchoreo/verify-openchoreo.sh"
'"$1"
}

@test "every check runs and reports even after one fails, and the run fails" {
  run drive 'for c in "${CHECKS[@]}"; do eval "check_${c}() { true; }"; done
check_planes() { echo "ClusterObservabilityPlane default is not connected"; return 1; }
measure_footprint() { FOOTPRINT="100 ns/pod"; }
main'
  [ "$status" -ne 0 ]
  [ "$(grep -cE '^(PASS|FAIL) ' <<<"$output")" -eq 14 ]
  [[ "$output" == *"FAIL planes: ClusterObservabilityPlane default is not connected"* ]]
  [[ "$output" == *"PASS releases"*"PASS pods"*"FAIL planes"*"PASS defaults"*"PASS smoke"*"PASS footprint"* ]]
  [[ "$output" == *"13 passed, 1 failed"* ]]
}

@test "named checks run alone" {
  run drive 'for c in "${CHECKS[@]}"; do eval "check_${c}() { true; }"; done
main api occ'
  [ "$status" -eq 0 ]
  [ "$(grep -E '^(PASS|FAIL) ' <<<"$output")" = "$(printf 'PASS api\nPASS occ')" ]
}

@test "an unknown check is refused" {
  run drive 'main nonesuch'
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown check 'nonesuch'"* ]]
}

@test "planes names the plane that is not connected" {
  fake kubectl 'case "$*" in
  *"clusterdataplane default -o jsonpath={.status.agentConnection.connected}") printf true ;;
  *"clusterobservabilityplane default -o jsonpath={.status.agentConnection.connected}") printf false ;;
  *"observabilityPlaneRef"*) printf ClusterObservabilityPlane/default ;;
esac'
  fake curl 'printf 200'
  run drive 'check_planes'
  [ "$status" -ne 0 ]
  [ "$output" = "ClusterObservabilityPlane default is not connected" ]
}

@test "namespaces fails naming a stray environment label" {
  fake kubectl 'case "$*" in
  "get namespace "*" -o name") echo "namespace/$3" ;;
  "get namespace "*" -o jsonpath="*) ;;
  "get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify"*) printf "dp-default-smoke-development-79260d10\nstray-test\n" ;;
esac'
  run drive 'check_namespaces'
  [ "$status" -ne 0 ]
  [[ "$output" == *"namespaces outside dp-* carry openchoreo.dev/environment: stray-test"* ]]
}

@test "namespaces fails when a system namespace carries the environment label" {
  fake kubectl 'case "$*" in
  "get namespace "*" -o name") echo "namespace/$3" ;;
  "get namespace thunder -o jsonpath="*) printf production ;;
  "get namespace "*" -o jsonpath="*) ;;
  "get namespaces -l "*) ;;
esac'
  run drive 'check_namespaces'
  [ "$status" -ne 0 ]
  [[ "$output" == *"system namespace thunder carries openchoreo.dev/environment"* ]]
}

@test "footprint skips the metrics module's pods and fails above the budget" {
  fake kubectl 'case "$*" in
  "top pods -n openchoreo-observability-plane --no-headers") printf "opensearch-master-0 26m 5500Mi\nprometheus-openchoreo-observability-0 10m 3000Mi\nkube-state-metrics-6d8f-x 1m 40Mi\n" ;;
  "top pods -n openchoreo-control-plane --no-headers") printf "backstage-5f-x 4m 1Gi\n" ;;
  "top pods -n "*) ;;
esac'
  run drive 'measure_footprint; printf "%s\n" "$FOOTPRINT"; check_footprint'
  [ "$status" -ne 0 ]
  [[ "$output" == *"5500 openchoreo-observability-plane/opensearch-master-0"* ]]
  [[ "$output" == *"1024 openchoreo-control-plane/backstage-5f-x"* ]]
  [[ "$output" != *prometheus-openchoreo* && "$output" != *kube-state-metrics* ]]
  [[ "$output" == *"this layer's pods use 6524 MiB, more than 6144 MiB"* ]]
}

@test "footprint passes within the budget" {
  fake kubectl 'case "$*" in
  "top pods -n openchoreo-observability-plane --no-headers") printf "opensearch-master-0 26m 1300Mi\n" ;;
  "top pods -n "*) ;;
esac'
  run drive 'measure_footprint; check_footprint'
  [ "$status" -eq 0 ]
}

@test "jwt_lifetime reads exp - iat from a token" {
  payload="$(printf '{"iat":1000,"exp":4600,"client_id":"service_mcp_client"}' | base64 -w0 | tr '/+' '_-' | tr -d '=')"
  run drive "jwt_lifetime 'eyJhbGciOiJSUzI1NiJ9.$payload.sig'"
  [ "$status" -eq 0 ]
  [ "$output" = 3600 ]
}

@test "MCP answers are read from JSON or from an event stream" {
  run drive "printf 'event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"a\"}]}}\n\n' | mcp_json | jq -r '.result.tools | length'"
  [ "$output" = 1 ]
  run drive "printf '{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[]}}' | mcp_json | jq -r '.result.tools | length'"
  [ "$output" = 0 ]
}

# identity_fakes: a ThunderID whose answers FAKE_* variables steer, and the credentials Secret
identity_fakes() {
  fake kubectl 'case "$*" in
  *"get secret openchoreo-credentials -o json")
    printf "{\"data\":{\"thunder-system-app-client-secret\":\"%s\",\"user-admin-password\":\"%s\"}}" \
      "$(printf sys-secret | base64 -w0)" "$(printf generated-password | base64 -w0)" ;;
esac'
  fake curl 'body=""
if [[ " $* " == *" @- "* || " $* " == *" -K - "* ]]; then body="$(cat)"; fi
url="${*: -1}"
case "$url" in
  *"/.well-known/openid-configuration") printf "{\"issuer\":\"%s\"}" "${FAKE_ISSUER:-http://thunder.openchoreo.localhost:8180}" ;;
  *"/oauth2/token") printf "{\"access_token\":\"tok\"}" ;;
  *"/applications") printf "{\"applications\":[{\"clientId\":\"openchoreo-backstage-client\",\"id\":\"bs\"}%s]}" "${FAKE_EXTRA_APP:-}" ;;
  *"/applications/bs") printf "{\"inboundAuthConfig\":[{\"config\":{\"redirectUris\":[%s]}}]}" "${FAKE_REDIRECTS:-\"http://openchoreo.localhost:8180/api/auth/openchoreo-auth/handler/frame\"}" ;;
  *"/user-types") printf "{\"types\":[{\"name\":\"openchoreo-user\",\"allowSelfRegistration\":%s}]}" "${FAKE_SELF_REG:-false}" ;;
  *"/oauth2/authorize"*) printf "http://thunder.openchoreo.localhost:8180/gate/signin?applicationId=01900000-0000-7000-8001-000000000063&executionId=ex1" ;;
  *"/flow/execute")
    if [[ "$body" == *generated-password* ]]; then printf "{\"flowStatus\":\"COMPLETE\"}"
    elif [[ "$body" == *inputs* ]]; then printf "{\"flowStatus\":\"%s\"}" "${FAKE_PUBLISHED_STATUS:-INCOMPLETE}"
    else printf "{\"flowStatus\":\"INCOMPLETE\",\"challengeToken\":\"ct\"}"; fi ;;
esac'
}

@test "identity passes against a ThunderID that behaves" {
  identity_fakes
  run drive 'check_identity'
  [ "$status" -eq 0 ]
}

@test "identity names every problem it finds" {
  identity_fakes
  export FAKE_ISSUER="http://thunder.openchoreo.localhost:$((8000 + 80))" FAKE_SELF_REG=true FAKE_PUBLISHED_STATUS=COMPLETE
  export FAKE_EXTRA_APP=',{"clientId":"customer-portal-client","id":"cp"}'
  export FAKE_REDIRECTS='"http://openchoreo.localhost:8180/api/auth/openchoreo-auth/handler/frame","http://localhost:7007/x"'
  run drive 'check_identity'
  [ "$status" -ne 0 ]
  [[ "$output" == *"discovery issuer is '$FAKE_ISSUER'"* ]]
  [[ "$output" == *"sample application customer-portal-client exists"* ]]
  [[ "$output" == *"the portal's redirect URIs are"* ]]
  [[ "$output" == *"user type openchoreo-user allows self-registration (true)"* ]]
  [[ "$output" == *"admin@openchoreo.dev signs in with the published password (COMPLETE)"* ]]
}

@test "identity never passes a secret as an argument" {
  identity_fakes
  run drive 'check_identity'
  run ! grep -qE 'sys-secret|generated-password' "$CALLS"
}

@test "the smoke clean-up deletes the Component and Workload and waits for them to go" {
  fake kubectl 'case "$*" in
  "get deployments -A -l openchoreo.dev/component=podinfo-smoke -o name") ;;
  "-n default get component/podinfo-smoke workload/podinfo-smoke -o name --ignore-not-found") ;;
esac'
  mkdir -p "$BATS_TEST_TMPDIR/occ-home"
  run drive "smoke_cleanup '$BATS_TEST_TMPDIR/occ-home'"
  [ "$status" -eq 0 ]
  grep -q 'kubectl -n default delete component/podinfo-smoke workload/podinfo-smoke --ignore-not-found --wait=false' "$CALLS"
  [ ! -e "$BATS_TEST_TMPDIR/occ-home" ]
}

@test "defaults reads an Environment without isProduction as not production" {
  fake kubectl 'case "$*" in
  "-n default get environments -o json")
    printf "{\"items\":[{\"metadata\":{\"name\":\"development\"},\"spec\":{}},{\"metadata\":{\"name\":\"staging\"},\"spec\":{}},{\"metadata\":{\"name\":\"production\"},\"spec\":{\"isProduction\":true}}]}" ;;
  *) exit 1 ;;
esac'
  run drive 'check_defaults'
  [ "$status" -ne 0 ]
  [[ "$output" != *"Environments are"* ]]
}

@test "defaults accepts an empty allowedWorkflows list and names a type that allows a workflow" {
  fake kubectl 'case "$*" in
  "-n default get environments -o json") printf "{\"items\":[]}" ;;
  "-n default get projects -o json") printf "{\"items\":[]}" ;;
  "-n default get projectreleasebindings -o json") printf "{\"items\":[]}" ;;
  "get clustercomponenttypes -o json")
    printf "{\"items\":[{\"metadata\":{\"name\":\"rollout-service\"},\"spec\":{\"allowedWorkflows\":[]}},{\"metadata\":{\"name\":\"worker\"},\"spec\":{}},{\"metadata\":{\"name\":\"service\"},\"spec\":{\"allowedWorkflows\":[\"docker\"]}}]}" ;;
  *) exit 1 ;;
esac'
  run drive 'check_defaults'
  [ "$status" -ne 0 ]
  [[ "$output" == *"ClusterComponentTypes that allow workflows: service"* ]]
  [[ "$output" != *"rollout-service"* ]]
}

# smoke_fakes: a cluster and occ on which the smoke check passes; FAKE_STUCK=1 leaves the smoke
# Deployment behind after the clean-up deletes the Component
smoke_fakes() {
  fake kubectl 'case "$*" in
  "get deployments -A -l openchoreo.dev/component=podinfo-smoke -o jsonpath={.items[0].metadata.namespace}") printf dp-default-smoke-development-79260d10 ;;
  "get deployments -A -l openchoreo.dev/component=podinfo-smoke -o name") if [[ -n "${FAKE_STUCK:-}" ]]; then echo deployment.apps/podinfo-smoke-1a2b; fi ;;
  "get namespace dp-default-smoke-development-79260d10 -o json")
    printf "{\"metadata\":{\"labels\":{\"openchoreo.dev/environment\":\"development\",\"openchoreo.dev/project\":\"smoke\",\"openchoreo.dev/namespace\":\"default\"}}}" ;;
  *"get httproute"*)
    printf "{\"items\":[{\"spec\":{\"hostnames\":[\"development-default.openchoreoapis.localhost\"],\"rules\":[{\"matches\":[{\"path\":{\"value\":\"/podinfo-smoke-http\"}}]}]}}]}" ;;
esac'
  fake curl 'printf "{\"version\":\"6.17.0\"}"'
  fake occ 'if [[ "$1" == auditlogs ]]; then echo "{\"action\":\"create_component\"}"; fi'
}

# SMOKE: the helpers the smoke check calls that talk to ThunderID, the observer and occ's login
SMOKE='CLEANUP_SECONDS=0
occ_session() { mktemp -d; }
token() { echo tok; }
bearer() { cat >"$BATS_TEST_TMPDIR/logs-query"; printf "{\"logs\":[{\"log\":\"started\"}]}"; }
'

@test "a smoke run that cleans up passes, and asks for the logs and audit records of this run only" {
  smoke_fakes
  run drive "$SMOKE"'check smoke check_smoke; report_exit'
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS smoke"* ]]
  start="$(sed -n 's/^occ auditlogs --start \([^ ]*\) --search podinfo-smoke --result success -o json$/\1/p' "$CALLS")"
  [[ "$start" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  [ "$(jq -r '.startTime' "$BATS_TEST_TMPDIR/logs-query")" = "$start" ]
  (($(date -u +%s) - $(date -u -d "$start" +%s) < 60))
  run ! grep -q -- '--since' "$CALLS"
}

@test "a smoke run whose clean-up leaves the Deployment behind fails" {
  smoke_fakes
  export FAKE_STUCK=1
  run drive "$SMOKE"'check smoke check_smoke; report_exit'
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL smoke: the smoke Component, Workload or Deployment was not removed within 0s"* ]]
}

@test "the smoke clean-up returns non-zero while the Deployment stays" {
  fake kubectl 'case "$*" in
  "get deployments -A -l openchoreo.dev/component=podinfo-smoke -o name") echo deployment.apps/podinfo-smoke-1a2b ;;
esac'
  run drive "CLEANUP_SECONDS=0; smoke_cleanup ''"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not removed within 0s"* ]]
}

@test "the secrets clean-up names a namespace or OpenBao path it could not remove" {
  fake kubectl 'case "$*" in "delete namespace "*) exit 1 ;; esac'
  run drive 'bao_as_writer() { return 1; }; secrets_cleanup oss-platform-verify-core-1-2 1-2'
  [ "$status" -ne 0 ]
  [[ "$output" == *"the temporary namespace oss-platform-verify-core-1-2 was not removed within 60s"* ]]
  [[ "$output" == *"the OpenBao path secret/oss-platform-verify/1-2 was not removed"* ]]
  fake kubectl
  run drive 'bao_as_writer() { cat >/dev/null; }; secrets_cleanup oss-platform-verify-core-1-2 1-2'
  [ "$status" -eq 0 ]
}

# CREDENTIALS_STUBS: a credentials Secret, OpenSearch and log count that pass, so a test steers
# OpenBao alone
CREDENTIALS_STUBS='CREDENTIALS=(true)
secret_of() { printf generated; }
opensearch_code() { if [[ "$1:$2" == admin:generated ]]; then printf 200; else printf 401; fi; }
opensearch_banner_records() { echo "${FAKE_BANNER:-0}"; }
'

# openbao_exec_kubectl: bao status exits FAKE_BAO_STATUS; the token lookup prints FAKE_BAO_STATE
openbao_exec_kubectl() {
  fake kubectl 'case "$*" in
  *"bao status"*) exit "${FAKE_BAO_STATUS:-0}" ;;
  "-n openbao exec -i openbao-0 -- sh -c "*) cat >/dev/null; printf "%s\n" "${FAKE_BAO_STATE:-rejected}" ;;
esac'
}

@test "credentials passes when OpenBao itself refuses both tokens" {
  openbao_exec_kubectl
  run drive "$CREDENTIALS_STUBS"'check_credentials'
  [ "$status" -eq 0 ]
}

@test "credentials names an OpenBao that accepts a token" {
  openbao_exec_kubectl
  export FAKE_BAO_STATE=accepted
  run drive "$CREDENTIALS_STUBS"'check_credentials'
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenBao accepts the token root;OpenBao accepts the generated root token"* ]]
}

@test "credentials fails, instead of passing, when OpenBao cannot be asked" {
  openbao_exec_kubectl
  export FAKE_BAO_STATE='error: unable to upgrade connection: container not found ("openbao")'
  run drive "$CREDENTIALS_STUBS"'check_credentials'
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot ask OpenBao about the token root: error: unable to upgrade connection"* ]]
  export FAKE_BAO_STATUS=1 FAKE_BAO_STATE=rejected
  run drive "$CREDENTIALS_STUBS"'check_credentials'
  [ "$status" -ne 0 ]
  [ "$output" = "bao status fails in pod openbao/openbao-0, so no token was checked" ]
}

@test "credentials fails while OpenSearch holds OpenBao's start banner" {
  openbao_exec_kubectl
  export FAKE_BANNER=2
  run drive "$CREDENTIALS_STUBS"'check_credentials'
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenSearch's container logs hold 2 record(s) of OpenBao's start banner (root token or unseal key)"* ]]
}

@test "the banner count asks OpenSearch with the admin password on stdin only" {
  fake kubectl 'case "$*" in
  *"get secret openchoreo-credentials -o json") printf "{\"data\":{\"opensearch-admin-password\":\"%s\"}}" "$(printf generated-password | base64 -w0)" ;;
  *"exec -i opensearch-master-0"*) cat >"$BATS_TEST_TMPDIR/curl-config"; printf "{\"count\":0}" ;;
esac'
  run drive 'opensearch_banner_records'
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
  grep -q '^user = "admin:generated-password"$' "$BATS_TEST_TMPDIR/curl-config"
  run ! grep -q generated-password "$CALLS"
  grep -q 'kubernetes.namespace_name.*openbao.*Root Token.*Unseal Key' "$CALLS"
}
