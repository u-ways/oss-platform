#!/usr/bin/env bash
# Check the OpenChoreo core on the live cluster (design "Verification" of add-openchoreo-core).
# Every check runs, even after another fails; each prints one PASS or FAIL line.
#
# Usage: scripts/openchoreo/verify-openchoreo.sh [check…]   (default: every check, in order)
# Checks: releases pods planes defaults credentials secrets identity portal api occ mcp
#   namespaces smoke footprint
# Credentials reach curl, occ and the pods only on stdin or through the environment, never as
# arguments. `smoke` and `secrets` remove what they create, also after a failure or Ctrl+C.
# Environment: VERIFY_ROWS (scripts/lib/report.sh); OC_SMOKE_TIMEOUT (default 180 s).
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

CHECKS=(releases pods planes defaults credentials secrets identity portal api occ mcp namespaces smoke footprint)
CREDENTIALS=(python3 "$ROOT/scripts/openchoreo/credentials.py")
PORTAL=http://openchoreo.localhost:8180
API=http://api.openchoreo.localhost:8180
THUNDER=http://thunder.openchoreo.localhost:8180
OBSERVER=http://observer.openchoreo.localhost:11080
OP_NS=openchoreo-observability-plane
CLI_APP_ID=01900000-0000-7000-8001-000000000063
SAMPLE_CLIENTS=(customer-portal-client mcp-e2e-subject-client openchoreo-rca-agent openchoreo-finops-agent openchoreo-workload-publisher-client)
BACKSTAGE_REDIRECT="$PORTAL/api/auth/openchoreo-auth/handler/frame"
SMOKE_TIMEOUT="${OC_SMOKE_TIMEOUT:-180}"
# Seconds the smoke clean-up waits for the Component, Workload and Deployment to go (the spec's
# 120; tests lower it).
CLEANUP_SECONDS=120
BUDGET_MIB=6144

# --- helpers ------------------------------------------------------------------------------

secret_of() {
  "${CREDENTIALS[@]}" get "$1"
}

# curl_code <curl args…>: print only the HTTP status
curl_code() {
  curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$@" 2>/dev/null || printf '000'
}

# token <client-id> <secret key> post|basic [curl args…]: a client-credentials access token
# on stdout; the secret travels in a curl config on stdin
token() {
  local id=$1 key=$2 method=$3 secret out
  shift 3
  secret="$(secret_of "$key")" || return 1
  if [[ "$method" == basic ]]; then
    out="$(printf 'user = "%s:%s"\n' "$id" "$secret" | curl -sS --max-time 15 -K - \
      -d grant_type=client_credentials "$@" "$THUNDER/oauth2/token")" || return 1
  else
    out="$(printf 'data = "client_secret=%s"\n' "$secret" | curl -sS --max-time 15 -K - \
      -d grant_type=client_credentials -d "client_id=$id" "$@" "$THUNDER/oauth2/token")" || return 1
  fi
  jq -er '.access_token' <<<"$out" || {
    printf 'no access token for client %s: %s\n' "$id" "$(jq -r '.error_description // .error // "no answer"' <<<"$out" 2>/dev/null)"
    return 1
  }
}

# bearer <token> <curl args…>: curl with the token in a header from a 0600 config file, so
# stdin stays free for a request body (--data-binary @-)
bearer() {
  local token=$1 config status=0
  shift
  config="$(umask 077 && mktemp)"
  printf 'header = "Authorization: Bearer %s"\n' "$token" >"$config"
  curl -sS --max-time 20 -K "$config" "$@" || status=$?
  rm -f "$config"
  return "$status"
}

# jwt_lifetime <token>: exp - iat of a JWT
jwt_lifetime() {
  local payload=${1#*.}
  payload=${payload%%.*}
  payload=$(printf '%s' "$payload" | tr '_-' '/+')
  while ((${#payload} % 4)); do payload+="="; done
  printf '%s' "$payload" | base64 -d 2>/dev/null | jq -er '.exp - .iat'
}

# mcp_json: the JSON-RPC answer from a JSON body or the data: lines of an event stream
mcp_json() {
  local body
  body="$(cat)"
  if jq -e . >/dev/null 2>&1 <<<"$body"; then
    printf '%s\n' "$body"
  else
    sed -n 's/^data: *//p' <<<"$body" | tail -n1
  fi
}

# opensearch_code <user> <password>: HTTP status of OpenSearch's root as that user, from inside
# the OpenSearch pod; the credentials travel on stdin
opensearch_code() {
  printf 'user = "%s:%s"\n' "$1" "$2" |
    kubectl -n "$OP_NS" exec -i opensearch-master-0 -c opensearch -- \
      curl -sk -o /dev/null -w '%{http_code}' -K - https://localhost:9200/ 2>/dev/null || printf '000'
}

# bao_token_state <token on stdin>: "rejected" when OpenBao itself refuses the token (bao token
# lookup exits 2 with "permission denied"), "accepted" when it accepts it, and otherwise the
# error, because a failed exec or a local bao error proves nothing about the token
bao_token_state() {
  # shellcheck disable=SC2016 # the variables expand in the pod
  kubectl -n openbao exec -i openbao-0 -- sh -c 'read -r t || true
out=$(BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$t" bao token lookup 2>&1 >/dev/null); s=$?
case "$s:$out" in
  0:*) echo accepted ;;
  "2:"*"permission denied"*) echo rejected ;;
  *) printf "bao token lookup exited %s: %s\n" "$s" "$out" ;;
esac' 2>&1 || true
}

# bao_token_problem <what> <token on stdin>: print a problem unless OpenBao refuses the token
bao_token_problem() {
  local state
  state="$(bao_token_state)"
  case "$state" in
    rejected) ;;
    accepted) printf 'OpenBao accepts %s\n' "$1" ;;
    *) printf 'cannot ask OpenBao about %s: %s\n' "$1" "$(sed -n '/[^[:space:]]/{p;q;}' <<<"$state")" ;;
  esac
}

# The dev server's start banner: its root token and unseal key lines.
BANNER_QUERY='{"query":{"bool":{"filter":[{"term":{"kubernetes.namespace_name":"openbao"}},{"bool":{"should":[{"wildcard":{"log":"*Root Token*"}},{"wildcard":{"log":"*Unseal Key*"}}],"minimum_should_match":1}}]}}}'

# opensearch_banner_records: how many container-log records hold OpenBao's start banner (0 when
# no log index exists yet); the admin credentials travel on stdin
opensearch_banner_records() {
  local password
  password="$(secret_of opensearch-admin-password)" || return 1
  printf 'user = "admin:%s"\n' "$password" |
    kubectl -n "$OP_NS" exec -i opensearch-master-0 -c opensearch -- curl -sk --max-time 15 -K - \
      -H 'Content-Type: application/json' -d "$BANNER_QUERY" \
      'https://localhost:9200/container-logs-*/_count?allow_no_indices=true&ignore_unavailable=true' 2>/dev/null |
    jq -er '.count'
}

# bao_writer_login <service account>: true when the writer role accepts its token
bao_writer_login() {
  kubectl -n openbao create token "$1" --duration=10m |
    kubectl -n openbao exec -i openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 \
      bao write -field=token auth/kubernetes/login role=openchoreo-secret-writer-role jwt=- >/dev/null 2>&1
}

# bao_as_writer <script>: run the script in openbao-0 with BAO_TOKEN of the writer role; the
# script's own stdin is what follows the ServiceAccount token on this function's stdin
bao_as_writer() {
  # shellcheck disable=SC2016 # the script's variables expand in the pod
  {
    # kubectl create token ends without a newline; the script reads it as one line
    printf '%s\n' "$(kubectl -n openbao create token external-secrets-openbao --duration=10m)"
    cat
  } | kubectl -n openbao exec -i openbao-0 -- sh -c 'read -r jwt; export BAO_ADDR=http://127.0.0.1:8200
BAO_TOKEN=$(printf %s "$jwt" | bao write -field=token auth/kubernetes/login role=openchoreo-secret-writer-role jwt=-) || exit 1
export BAO_TOKEN; '"$1"
}

# occ_session: a temporary HOME logged in as oss-platform-automation; prints the directory
occ_session() {
  local home
  home="$(mktemp -d)"
  (
    export HOME="$home" OCC_CLIENT_ID=oss-platform-automation
    OCC_CLIENT_SECRET="$(secret_of automation-client-secret)" || exit 1
    export OCC_CLIENT_SECRET
    occ config controlplane update default --url "$API" >/dev/null &&
      occ login --client-credentials >/dev/null 2>&1
  ) || {
    rm -rf "$home"
    return 1
  }
  printf '%s\n' "$home"
}

contract() {
  yq -r "$1" "$OC_DIR/namespaces.yaml"
}

# --- checks -------------------------------------------------------------------------------

check_releases() {
  local releases release ns _ problems=() want status got
  releases="$(helm list -A -o json)" || return 1
  while read -r release ns _; do
    oc_release "$release"
    want="$REL_CHART-$REL_VERSION"
    status="$(jq -r --arg r "$release" --arg n "$ns" '.[] | select(.name == $r and .namespace == $n) | .status' <<<"$releases")"
    got="$(jq -r --arg r "$release" --arg n "$ns" '.[] | select(.name == $r and .namespace == $n) | .chart' <<<"$releases")"
    if [[ -z "$status" ]]; then
      problems+=("$release is not installed in $ns")
    elif [[ "$status" != deployed || "$got" != "$want" ]]; then
      problems+=("$release is $got ($status), want $want (deployed)")
    fi
  done < <(oc_releases)
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_pods() {
  local ns excluded_ns regex problems=() line
  excluded_ns="$(contract '.excludedPods.namespace')"
  regex="$(contract '.excludedPods.nameRegex')"
  while IFS= read -r ns; do
    line="$(kubectl -n "$ns" get deployments,statefulsets,daemonsets -o json | jq -r --arg ns "$ns" \
      --arg ex "$excluded_ns" --arg re "$regex" '.items[]
        | select(($ns != $ex) or ((.metadata.name + "-x") | test($re) | not))
        | (if .kind == "DaemonSet" then [.status.numberReady // 0, .status.desiredNumberScheduled // 0]
           else [.status.readyReplicas // 0, .spec.replicas // 0] end) as $r
        | select($r[0] < $r[1]) | "\(.kind) \($ns)/\(.metadata.name) \($r[0])/\($r[1]) ready"')" || return 1
    if [[ -n "$line" ]]; then problems+=("$line"); fi
    line="$(kubectl -n "$ns" get pods -o json | jq -r --arg ns "$ns" --arg ex "$excluded_ns" --arg re "$regex" '.items[]
        | select(($ns != $ex) or (.metadata.name | test($re) | not))
        | .metadata.name as $p | (.status.containerStatuses // [])[], (.status.initContainerStatuses // [])[]
        | select(.state.waiting.reason // "" | test("CrashLoopBackOff|ImagePullBackOff|ErrImagePull"))
        | "pod \($ns)/\($p) \(.name) \(.state.waiting.reason)"')" || return 1
    if [[ -n "$line" ]]; then problems+=("$line"); fi
  done < <(contract '.systemNamespaces[]')
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(printf '%s; ' "${problems[@]}" | tr '\n' ' ')"
    return 1
  }
}

check_planes() {
  local problems=() ref
  [[ "$(kubectl get clusterdataplane default -o 'jsonpath={.status.agentConnection.connected}' 2>/dev/null)" == true ]] ||
    problems+=("ClusterDataPlane default is not connected")
  [[ "$(kubectl get clusterobservabilityplane default -o 'jsonpath={.status.agentConnection.connected}' 2>/dev/null)" == true ]] ||
    problems+=("ClusterObservabilityPlane default is not connected")
  ref="$(kubectl get clusterdataplane default -o 'jsonpath={.spec.observabilityPlaneRef.kind}/{.spec.observabilityPlaneRef.name}' 2>/dev/null)" || ref=""
  [[ "$ref" == ClusterObservabilityPlane/default ]] ||
    problems+=("ClusterDataPlane default references '$ref', not ClusterObservabilityPlane/default")
  [[ "$(curl_code "$OBSERVER/health")" == 200 ]] || problems+=("$OBSERVER/health does not answer 200")
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_defaults() {
  local problems=() got want name traits=()
  # The controller rewrites the spec and omits a false isProduction, so absent means false.
  got="$(kubectl -n default get environments -o json | jq -r '[.items[] | "\(.metadata.name)=\(.spec.isProduction // false)"] | sort | join(" ")')" || return 1
  want="development=false production=true staging=false"
  [[ "$got" == "$want" ]] || problems+=("Environments are '$got', want '$want'")
  got="$(kubectl -n default get deploymentpipeline default -o json 2>/dev/null |
    jq -r '[.spec.promotionPaths[] | .sourceEnvironmentRef.name as $s | .targetEnvironmentRefs[] | "\($s)>\(.name)"] | sort | join(" ")')" || got=""
  [[ "$got" == "development>staging staging>production" ]] || problems+=("DeploymentPipeline default promotes '$got'")
  got="$(kubectl -n default get projects -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')" || return 1
  for name in default smoke; do
    [[ " $got " == *" $name "* ]] || problems+=("Project $name is missing")
  done
  kubectl get clusterprojecttype default >/dev/null 2>&1 || problems+=("ClusterProjectType default is missing")
  for name in service web-application worker scheduled-task; do
    kubectl get clustercomponenttype "$name" >/dev/null 2>&1 || problems+=("ClusterComponentType $name is missing")
  done
  mapfile -t traits < <(yq -N -r 'select(.kind == "ClusterTrait") | .metadata.name' "$OC_DIR"/defaults/upstream/component-traits/*.yaml)
  for name in "${traits[@]}"; do
    kubectl get clustertrait "$name" >/dev/null 2>&1 || problems+=("ClusterTrait $name is missing")
  done
  got="$(kubectl get clusterworkflowplanes -o name 2>/dev/null; kubectl get workflowplanes -A -o name 2>/dev/null; kubectl get namespace openchoreo-workflow-plane -o name 2>/dev/null)" || true
  [[ -z "$got" ]] || problems+=("workflow plane objects exist: ${got//$'\n'/ }")
  # An empty list allows no workflow (add-progressive-delivery's rollout-service sets allowedWorkflows: []).
  got="$(kubectl get clustercomponenttypes -o json | jq -r '[.items[] | select((.spec.allowedWorkflows // []) | length > 0) | .metadata.name] | join(" ")')" || return 1
  [[ -z "$got" ]] || problems+=("ClusterComponentTypes that allow workflows: $got")
  got="$(kubectl -n default get projectreleasebindings -o json | jq -r '[.items[]
    | select((.status.conditions // []) | any(.type == "Ready" and .status == "True") | not) | .metadata.name] | join(" ")')" || return 1
  [[ -z "$got" ]] || problems+=("ProjectReleaseBindings not Ready: $got")
  for name in default-development default-staging default-production smoke-development; do
    kubectl -n default get projectreleasebinding "$name" >/dev/null 2>&1 || problems+=("ProjectReleaseBinding $name is missing")
  done
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_credentials() {
  local problems=() out user password line count
  out="$("${CREDENTIALS[@]}" check 2>&1)" || problems+=("${out#error: }")
  while IFS= read -r line; do
    user="${line%%:*}"
    password="${line#*:}"
    [[ "$(opensearch_code "$user" "$password")" == 401 ]] || problems+=("OpenSearch accepts $user with its published password")
  done < <(sed -n 's/^opensearch-user \([^ ]*\).*/\1/p' "$OC_DIR/published-defaults.txt")
  [[ "$(opensearch_code admin "$(secret_of opensearch-admin-password)")" == 200 ]] ||
    problems+=("OpenSearch rejects admin with the generated password")
  # The dev server prints its root token on every start; the logs module must not have kept it.
  count="$(opensearch_banner_records)" || count=""
  if [[ ! "$count" =~ ^[0-9]+$ ]]; then
    problems+=("cannot count OpenBao's start banner in OpenSearch's container logs")
  elif ((count > 0)); then
    problems+=("OpenSearch's container logs hold $count record(s) of OpenBao's start banner (root token or unseal key)")
  fi
  # A positive control first: only a server that answers can refuse a token.
  if ! kubectl -n openbao exec openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 bao status >/dev/null 2>&1; then
    problems+=("bao status fails in pod openbao/openbao-0, so no token was checked")
  else
    line="$(printf root | bao_token_problem "the token root")"
    if [[ -n "$line" ]]; then problems+=("$line"); fi
    line="$(secret_of openbao-root-token | bao_token_problem "the generated root token")"
    if [[ -n "$line" ]]; then problems+=("$line"); fi
  fi
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

# secrets_cleanup <namespace> <run>: delete the secrets check's namespace and OpenBao path;
# name what was not removed and return 1. It runs from the check's EXIT trap, outside the
# check's 2>&1, so it names them on stdout, which the report reads.
secrets_cleanup() {
  local ns=$1 run=$2 status=0
  kubectl delete namespace "$ns" --ignore-not-found --timeout=60s >/dev/null 2>&1 || {
    echo "the temporary namespace $ns was not removed within 60s"
    status=1
  }
  bao_as_writer "bao delete secret/metadata/oss-platform-verify/$run >/dev/null" </dev/null >/dev/null 2>&1 || {
    echo "the OpenBao path secret/oss-platform-verify/$run was not removed"
    status=1
  }
  return "$status"
}

check_secrets() {
  local run ns written got deadline
  [[ "$(kubectl get clustersecretstore default -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}')" == True ]] || {
    echo "ClusterSecretStore default is not Ready"
    return 1
  }
  bao_writer_login external-secrets-openbao || {
    echo "the writer role refuses ServiceAccount openbao/external-secrets-openbao"
    return 1
  }
  if bao_writer_login default; then
    echo "the writer role accepts ServiceAccount openbao/default"
    return 1
  fi
  run="$(date +%s)-$RANDOM"
  ns="oss-platform-verify-core-${run//[^0-9a-z]/-}"
  kube_random_value written
  # shellcheck disable=SC2064 # expand now: the trap must remove this run's objects
  # An exit in the EXIT trap sets the check's status, so a failed clean-up fails the check.
  trap "secrets_cleanup '$ns' '$run' || exit 1" EXIT
  # Raw KV v2 paths: \`bao kv\` first reads sys/internal/ui/mounts, which the writer policy does
  # not grant.
  printf '%s\n' "$written" | bao_as_writer "read -r value; printf '{\"data\":{\"value\":\"%s\"}}' \"\$value\" | bao write secret/data/oss-platform-verify/$run - >/dev/null" || {
    echo "cannot write secret/oss-platform-verify/$run through Kubernetes auth"
    return 1
  }
  jq -n --arg ns "$ns" --arg key "oss-platform-verify/$run" '{apiVersion: "v1", kind: "List", items: [
    {apiVersion: "v1", kind: "Namespace", metadata: {name: $ns, labels: {"oss-platform.dev/verify": "platform-core"}}},
    {apiVersion: "external-secrets.io/v1", kind: "ExternalSecret", metadata: {name: "verify", namespace: $ns},
     spec: {refreshInterval: "10s", secretStoreRef: {kind: "ClusterSecretStore", name: "default"},
       target: {name: "verify"}, data: [{secretKey: "value", remoteRef: {key: $key, property: "value"}}]}}]}' |
    kubectl create -f - >/dev/null || return 1
  deadline=$((SECONDS + 60))
  until got="$(kubectl -n "$ns" get secret verify -o 'jsonpath={.data.value}' 2>/dev/null)" && [[ -n "$got" ]]; do
    ((SECONDS < deadline)) || {
      echo "the ExternalSecret did not sync within 60s"
      return 1
    }
    sleep "$KUBE_POLL_INTERVAL"
  done
  [[ "$(printf '%s' "$got" | base64 -d)" == "$written" ]] || {
    echo "the synced value differs from the value written"
    return 1
  }
}

check_identity() {
  local problems=() system apps id location execution step challenge status
  local issuer password published
  issuer="$(curl -sS --max-time 15 "$THUNDER/.well-known/openid-configuration" | jq -r '.issuer // empty')" || issuer=""
  [[ "$issuer" == "$THUNDER" ]] || problems+=("discovery issuer is '$issuer'")
  system="$(token openchoreo-system-app thunder-system-app-client-secret post -d scope=system -d "resource=$THUNDER/mcp")" || {
    echo "cannot get a system application token: $system"
    return 1
  }
  apps="$(bearer "$system" "$THUNDER/applications")" || return 1
  for id in "${SAMPLE_CLIENTS[@]}"; do
    jq -e --arg c "$id" '.applications[] | select(.clientId == $c)' <<<"$apps" >/dev/null && problems+=("sample application $id exists")
  done
  id="$(jq -r '.applications[] | select(.clientId == "openchoreo-backstage-client") | .id' <<<"$apps")"
  status="$(bearer "$system" "$THUNDER/applications/$id" | jq -c '[.inboundAuthConfig[].config.redirectUris[]?]')" || status=""
  [[ "$status" == "[\"$BACKSTAGE_REDIRECT\"]" ]] || problems+=("the portal's redirect URIs are $status")
  status="$(bearer "$system" "$THUNDER/user-types" | jq -r '.types[] | select(.name == "openchoreo-user") | .allowSelfRegistration')" || status=""
  [[ "$status" == false ]] || problems+=("user type openchoreo-user allows self-registration ($status)")

  # Sign in as admin@openchoreo.dev the way the sign-in page does: start the CLI application's
  # authorisation, then continue its flow execution (spike 1.3).
  for password in generated published; do
    location="$(curl -sS -o /dev/null -w '%{redirect_url}' --max-time 15 "$THUNDER/oauth2/authorize?client_id=openchoreo-cli&response_type=code&redirect_uri=http%3A%2F%2F127.0.0.1%3A55152%2Fauth-callback&scope=openid&state=verify&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256")" || location=""
    execution="$(sed -n 's/.*[?&]executionId=\([^&]*\).*/\1/p' <<<"$location")"
    [[ "$location" == *"applicationId=$CLI_APP_ID"* && -n "$execution" ]] || {
      problems+=("the CLI application's authorisation did not start a sign-in flow")
      break
    }
    step="$(printf '{"executionId":"%s"}' "$execution" | curl -sS --max-time 15 -H 'Content-Type: application/json' --data-binary @- "$THUNDER/flow/execute")" || step=""
    challenge="$(jq -r '.challengeToken // empty' <<<"$step" 2>/dev/null)"
    if [[ "$password" == generated ]]; then
      status="$({
        printf '{"executionId":"%s","challengeToken":"%s","action":"action_001","inputs":{"username":"admin@openchoreo.dev","password":"' "$execution" "$challenge"
        secret_of user-admin-password
        printf '"}}'
      } | curl -sS --max-time 15 -H 'Content-Type: application/json' --data-binary @- "$THUNDER/flow/execute" | jq -r '.flowStatus // empty')" || status=""
      [[ "$status" == COMPLETE ]] || problems+=("admin@openchoreo.dev cannot sign in with the generated password ($status)")
    else
      published="$(awk '$1 == "secret" && /admin@openchoreo\.dev/ {print $2; exit}' "$OC_DIR/published-defaults.txt")"
      status="$(printf '{"executionId":"%s","challengeToken":"%s","action":"action_001","inputs":{"username":"admin@openchoreo.dev","password":"%s"}}' \
        "$execution" "$challenge" "$published" |
        curl -sS --max-time 15 -H 'Content-Type: application/json' --data-binary @- "$THUNDER/flow/execute" | jq -r '.flowStatus // empty')" || status=""
      [[ -n "$status" && "$status" != COMPLETE ]] || problems+=("admin@openchoreo.dev signs in with the published password ($status)")
    fi
  done
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_portal() {
  local code
  code="$(curl_code "$PORTAL/")"
  [[ "$code" == 200 ]] || {
    echo "$PORTAL/ answers $code"
    return 1
  }
}

check_api() {
  local problems=() code automation body
  code="$(curl_code "$API/health")"
  [[ "$code" == 200 ]] || problems+=("/health answers $code without a token")
  code="$(curl_code "$API/api/v1/namespaces")"
  [[ "$code" == 401 ]] || problems+=("/api/v1/namespaces answers $code without a token, not 401")
  automation="$(token oss-platform-automation automation-client-secret post)" || {
    echo "cannot get an automation token: $automation"
    return 1
  }
  body="$(bearer "$automation" -w '\n%{http_code}' "$API/api/v1/namespaces")" || body=""
  [[ "${body##*$'\n'}" == 200 ]] || problems+=("/api/v1/namespaces answers ${body##*$'\n'} with the automation token")
  jq -e '.items[] | select(.metadata.name == "default")' <<<"${body%$'\n'*}" >/dev/null 2>&1 ||
    problems+=("the namespace list does not contain default")
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_occ() {
  local home out
  home="$(occ_session)" || {
    echo "occ login --client-credentials failed as oss-platform-automation"
    return 1
  }
  out="$(HOME="$home" occ project list --namespace default 2>&1)" || out="error: $out"
  rm -rf "$home"
  [[ ! -e "$home" ]] || {
    echo "the temporary home $home was not removed"
    return 1
  }
  local names
  names=" $(awk 'NR > 1 {print $1}' <<<"$out" | tr '\n' ' ') "
  if [[ "$names" != *" default "* || "$names" != *" smoke "* ]]; then
    echo "occ project list does not list default and smoke: ${out%%$'\n'*}"
    return 1
  fi
}

check_mcp() {
  local problems=() mcp_token lifetime url code answer tools
  mcp_token="$(token service_mcp_client service-mcp-client-secret basic)" || {
    echo "cannot get a service MCP client token: $mcp_token"
    return 1
  }
  lifetime="$(jwt_lifetime "$mcp_token")" || lifetime=""
  [[ -n "$lifetime" ]] && ((lifetime <= 3600)) || problems+=("the service MCP token lives ${lifetime:-?}s, more than 3600s")
  for url in "$API/mcp" "$OBSERVER/mcp"; do
    code="$(curl_code -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$url")"
    [[ "$code" == 401 ]] || problems+=("$url answers $code without a token, not 401")
    answer="$(bearer "$mcp_token" -D "$TMP_HEADERS" -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"verify-openchoreo","version":"1"}}}' "$url" | mcp_json)" || answer=""
    jq -e '.result.serverInfo' <<<"$answer" >/dev/null 2>&1 || {
      problems+=("$url does not answer initialize")
      continue
    }
    local session=()
    if grep -qi '^mcp-session-id:' "$TMP_HEADERS"; then
      session=(-H "Mcp-Session-Id: $(grep -i '^mcp-session-id:' "$TMP_HEADERS" | head -n1 | cut -d: -f2- | tr -d ' \r')")
    fi
    bearer "$mcp_token" -o /dev/null "${session[@]}" -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$url" || true
    tools="$(bearer "$mcp_token" "${session[@]}" -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' "$url" | mcp_json | jq -r '.result.tools | length' 2>/dev/null)" || tools=0
    [[ "${tools:-0}" =~ ^[0-9]+$ ]] && ((tools > 0)) || problems+=("$url lists no tools")
  done
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

check_namespaces() {
  local problems=() ns label stray
  label="$(contract '.environmentNamespaces.labels.environment')"
  while IFS= read -r ns; do
    if ! kubectl get namespace "$ns" >/dev/null 2>&1; then
      problems+=("system namespace $ns is missing")
    elif [[ -n "$(kubectl get namespace "$ns" -o "jsonpath={.metadata.labels.${label//./\\.}}")" ]]; then
      problems+=("system namespace $ns carries $label")
    fi
  done < <(contract '.systemNamespaces[]')
  stray="$(stray_environment_namespaces)" || return 1
  [[ -z "$stray" ]] || problems+=("namespaces outside dp-* carry $label: ${stray//$'\n'/ }")
  ((${#problems[@]} == 0)) || {
    printf '%s\n' "$(IFS=';'; printf '%s' "${problems[*]}")"
    return 1
  }
}

# smoke_cleanup <occ home>: delete the smoke Component and Workload, and wait until they and
# the Deployment are gone; return 1, naming them on stdout (see secrets_cleanup), when they are
# still there after CLEANUP_SECONDS
smoke_cleanup() {
  local deadline=$((SECONDS + CLEANUP_SECONDS)) status=0
  kubectl -n default delete component/podinfo-smoke workload/podinfo-smoke --ignore-not-found --wait=false >/dev/null 2>&1 || true
  while [[ -n "$(kubectl get deployments -A -l openchoreo.dev/component=podinfo-smoke -o name 2>/dev/null)$(
    kubectl -n default get component/podinfo-smoke workload/podinfo-smoke -o name --ignore-not-found 2>/dev/null)" ]]; do
    ((SECONDS < deadline)) || {
      echo "the smoke Component, Workload or Deployment was not removed within ${CLEANUP_SECONDS}s"
      status=1
      break
    }
    sleep "$KUBE_POLL_INTERVAL"
  done
  if [[ -n "${1:-}" ]]; then rm -rf "$1"; fi
  return "$status"
}

check_smoke() {
  local home manifest ns labels route host path body version want logs now start audit deadline
  load_versions PROBE_IMAGE
  want="${PROBE_IMAGE%%@*}"
  want="${want##*:}"
  home="$(occ_session)" || {
    echo "occ login --client-credentials failed as oss-platform-automation"
    return 1
  }
  # shellcheck disable=SC2064 # expand now: the trap removes this run's objects
  # An exit in the EXIT trap sets the check's status, so a failed clean-up fails the check.
  trap "smoke_cleanup '$home' || exit 1" EXIT
  trap 'exit 130' INT TERM
  manifest="$home/podinfo-smoke.yaml"
  sed "s|@@PROBE_IMAGE@@|$PROBE_IMAGE|" "$OC_DIR/smoke/podinfo-smoke.yaml" >"$manifest"
  # The logs and the audit record must be this run's, not an earlier run's.
  start="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  HOME="$home" occ apply -f "$manifest" >/dev/null || {
    echo "occ apply of the smoke component failed"
    return 1
  }
  kubectl -n default wait --for=condition=Ready component/podinfo-smoke --timeout="${SMOKE_TIMEOUT}s" >/dev/null || {
    echo "component/podinfo-smoke did not become Ready within ${SMOKE_TIMEOUT}s"
    return 1
  }
  deadline=$((SECONDS + SMOKE_TIMEOUT))
  until ns="$(kubectl get deployments -A -l openchoreo.dev/component=podinfo-smoke -o 'jsonpath={.items[0].metadata.namespace}' 2>/dev/null)" && [[ -n "$ns" ]]; do
    ((SECONDS < deadline)) || {
      echo "no Deployment labelled openchoreo.dev/component=podinfo-smoke within ${SMOKE_TIMEOUT}s"
      return 1
    }
    sleep "$KUBE_POLL_INTERVAL"
  done
  kubectl -n "$ns" wait --for=condition=Available deployment -l openchoreo.dev/component=podinfo-smoke \
    --timeout="$((deadline > SECONDS ? deadline - SECONDS : 1))s" >/dev/null || {
    echo "the smoke Deployment in $ns did not become Available within ${SMOKE_TIMEOUT}s"
    return 1
  }
  [[ "$ns" =~ ^dp-default-smoke-development-[0-9a-f]{8}$ ]] || {
    echo "the smoke namespace $ns does not match the contract"
    return 1
  }
  labels="$(kubectl get namespace "$ns" -o json | jq -r '.metadata.labels | "\(."openchoreo.dev/environment")/\(."openchoreo.dev/project")/\(."openchoreo.dev/namespace")"')"
  [[ "$labels" == development/smoke/default ]] || {
    echo "namespace $ns is labelled environment/project/namespace $labels, want development/smoke/default"
    return 1
  }
  route="$(kubectl -n "$ns" get httproute -l openchoreo.dev/component=podinfo-smoke -o json)" || return 1
  host="$(jq -r '.items[0].spec.hostnames[0]' <<<"$route")"
  path="$(jq -r '.items[0].spec.rules[0].matches[0].path.value' <<<"$route")"
  [[ "$host" == development-default.openchoreoapis.localhost && "$path" == /podinfo-smoke-http ]] || {
    echo "the smoke route is $host$path, want development-default.openchoreoapis.localhost/podinfo-smoke-http"
    return 1
  }
  deadline=$((SECONDS + 60))
  until body="$(curl -fsS --max-time 5 --resolve "$host:19080:127.0.0.1" "http://$host:19080$path/" 2>/dev/null)"; do
    ((SECONDS < deadline)) || {
      echo "http://$host:19080$path/ did not answer 200 within 60s"
      return 1
    }
    sleep "$KUBE_POLL_INTERVAL"
  done
  version="$(jq -r '.version // empty' <<<"$body")"
  [[ "$version" == "$want" ]] || {
    echo "podinfo answered version '$version', want $want"
    return 1
  }

  # The observer finds the component's logs, and the audit trail records the occ apply, both
  # from the moment this run applied it.
  deadline=$((SECONDS + 120))
  until [[ "${logs:-0}" =~ ^[0-9]+$ ]] && ((${logs:-0} > 0)); do
    ((SECONDS < deadline)) || {
      echo "the observer returned no log line for podinfo-smoke within 120s"
      return 1
    }
    sleep "$KUBE_POLL_INTERVAL"
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    logs="$(token oss-platform-automation automation-client-secret post | {
      read -r t
      printf '{"startTime":"%s","endTime":"%s","limit":5,"searchScope":{"namespace":"default","project":"smoke","component":"podinfo-smoke","environment":"development"}}' "$start" "$now" |
        bearer "$t" -H 'Content-Type: application/json' --data-binary @- "$OBSERVER/api/v1/logs/query"
    } | jq -r '.logs | length' 2>/dev/null)" || logs=0
  done
  audit="$(HOME="$home" occ auditlogs --start "$start" --search podinfo-smoke --result success -o json 2>/dev/null | grep -c . || true)"
  ((audit > 0)) || {
    echo "occ auditlogs has no successful record for podinfo-smoke"
    return 1
  }
}

FOOTPRINT=""
measure_footprint() {
  local excluded_ns regex ns rows=""
  excluded_ns="$(contract '.excludedPods.namespace')"
  regex="$(contract '.excludedPods.nameRegex')"
  while IFS= read -r ns; do
    rows+="$(kubectl top pods -n "$ns" --no-headers 2>/dev/null | awk -v ns="$ns" -v ex="$excluded_ns" -v re="$regex" '
      { mem = $3; sub(/Mi$/, "", mem); if ($3 ~ /Gi$/) { sub(/Gi$/, "", mem); mem *= 1024 }
        if (ns == ex && $1 ~ re) next
        printf "%d %s/%s\n", mem, ns, $1 }')"$'\n'
  done < <(contract '.systemNamespaces[]')
  FOOTPRINT="$(sed '/^$/d' <<<"$rows" | sort -rn)"
}

check_footprint() {
  local total
  [[ -n "$FOOTPRINT" ]] || {
    echo "kubectl top returned no pods (is metrics-server running?)"
    return 1
  }
  total="$(awk '{t += $1} END {print t}' <<<"$FOOTPRINT")"
  ((total <= BUDGET_MIB)) || {
    echo "this layer's pods use ${total} MiB, more than ${BUDGET_MIB} MiB"
    return 1
  }
}

main() {
  local requested=("$@") name
  for name in "${requested[@]}"; do
    [[ " ${CHECKS[*]} " == *" $name "* ]] || die "unknown check '$name' (checks: ${CHECKS[*]})"
  done
  ((${#requested[@]} > 0)) || requested=("${CHECKS[@]}")
  load_versions OPENCHOREO_VERSION
  require_cmd kubectl helm jq yq curl python3 occ
  require_cluster
  TMP_HEADERS="$(mktemp)"
  trap 'rm -f "$TMP_HEADERS"' EXIT

  for name in "${CHECKS[@]}"; do
    [[ " ${requested[*]} " == *" $name "* ]] || continue
    if [[ "$name" == footprint ]]; then
      measure_footprint
      if [[ -n "$FOOTPRINT" ]]; then
        log "footprint: $(awk '{t += $1} END {print t}' <<<"$FOOTPRINT") MiB in total; largest: $(head -n5 <<<"$FOOTPRINT" | awk '{printf "%s%s %s MiB", sep, $2, $1; sep = ", "}')"
      fi
    fi
    check "$name" "check_$name"
  done
  report_exit
}

# Tests source this file to drive one phase or check at a time.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
