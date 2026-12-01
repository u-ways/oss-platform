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
