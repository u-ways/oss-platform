#!/usr/bin/env bats
# Tests for scripts/lib/kube.sh. Each case runs a small driver script that sources the
# libraries, so `die` ends the driver rather than the test.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0
  STATE="$XDG_STATE_HOME/oss-platform"
  mkdir -p "$STATE"
  printf 'apiVersion: v1\nkind: Config\n' >"$STATE/kubeconfig"
  fake kubectl
  fake helm
}

# drive <bash source>: run the source after sourcing common.sh and kube.sh
drive() {
  local body=$1
  bash -c 'set -euo pipefail
source "$REPO_ROOT/scripts/lib/common.sh"
source "$REPO_ROOT/scripts/lib/kube.sh"
'"$body"
}

@test "the caller's KUBECONFIG and HELM_KUBECONTEXT never reach kubectl or helm" {
  export KUBECONFIG=/elsewhere/config HELM_KUBECONTEXT=some-other-cluster
  run drive 'kubectl get pods; helm list; require_cluster'
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$KUBE_ENV_LOG")" -ge 5 ]
  run grep -v "KUBECONFIG=$STATE/kubeconfig HELM_KUBECONTEXT=k3d-oss-platform\$" "$KUBE_ENV_LOG"
  [ -z "$output" ]
}

@test "the constants name the oss-platform cluster" {
  run drive 'printf "%s\n" "$CLUSTER_NAME" "$KUBE_CONTEXT" "$SERVER_NODE" "$LB_NODE" "$CLUSTER_NETWORK" "$KUBECONFIG_FILE"'
  [ "$output" = "$(printf 'oss-platform\nk3d-oss-platform\nk3d-oss-platform-server-0\nk3d-oss-platform-serverlb\nk3d-oss-platform\n%s' "$STATE/kubeconfig")" ]
}

@test "XDG_STATE_HOME moves the state directory" {
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  run drive 'printf "%s\n" "$KUBECONFIG"'
  [ "$output" = "$BATS_TEST_TMPDIR/state/oss-platform/kubeconfig" ]
}

@test "sourcing common.sh alone leaves KUBECONFIG untouched" {
  export KUBECONFIG=/elsewhere/config
  run bash -c 'source "$REPO_ROOT/scripts/lib/common.sh"; printf "%s|%s" "$KUBECONFIG" "${HELM_KUBECONTEXT:-unset}"'
  [ "$output" = "/elsewhere/config|unset" ]
}

@test "require_cluster passes against the oss-platform cluster" {
  run drive 'require_cluster; echo guarded'
  [ "$status" -eq 0 ]
  [ "$output" = guarded ]
}

# refused <reason fragment>: the guard failed with the hint and nothing was applied
refused() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"$1"* ]]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -qE '^kubectl (apply|create|delete|patch|replace)' "$CALLS"
}

@test "require_cluster stops before any change when the kubeconfig is missing" {
  rm "$STATE/kubeconfig"
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "no kubeconfig at $STATE/kubeconfig"
}

@test "require_cluster stops before any change on a wrong context" {
  export FAKE_KUBE_CONTEXT=kind-lab
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "is 'kind-lab', not k3d-oss-platform"
}

@test "require_cluster stops before any change when the API is not ready" {
  export FAKE_KUBE_READYZ="[-]etcd failed"
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "the Kubernetes API of the oss-platform cluster is not ready"
}

@test "require_cluster stops before any change on a wrong node name" {
  export FAKE_KUBE_NODE=kind-control-plane
  run drive 'require_cluster; kubectl apply -f manifest.yaml'
  refused "is not oss-platform (nodes: node/kind-control-plane)"
}

@test "wait_for_deployments polls until the Deployments exist, then waits for Available" {
  fake kubectl 'case "$*" in
  "-n kube-system get deployment coredns")
    n=$(cat "$BATS_TEST_TMPDIR/polls" 2>/dev/null || echo 0)
    echo $((n + 1)) >"$BATS_TEST_TMPDIR/polls"
    ((n >= 2)) || exit 1 ;;
esac
exit 0'
  run drive 'wait_for_deployments kube-system coredns metrics-server'
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/polls")" -eq 3 ]
  [ "$(grep -c 'get deployment coredns' "$CALLS")" -eq 3 ]
  grep -qE '^kubectl -n kube-system wait --for=condition=Available --timeout=[0-9]+s deployment/coredns deployment/metrics-server$' "$CALLS"
}

@test "wait_for_deployments gives up when a Deployment never appears" {
  export KUBE_WAIT_TIMEOUT=1 KUBE_POLL_INTERVAL=0.2
  fake kubectl 'exit 1'
  run drive 'wait_for_deployments kube-system nonesuch'
  [ "$status" -ne 0 ]
  [[ "$output" == *"deployment kube-system/nonesuch did not appear within 1s"* ]]
  run ! grep -q ' wait ' "$CALLS"
}

# A fake kubectl for the secret helpers: no namespace and no Secret exist unless the test
# says so (FAKE_NS_EXISTS, FAKE_SECRET_EXISTS); FAKE_CREATE_SECRET_OUTPUT and _STATUS steer
# the Secret's create.
fake_secret_kubectl() {
  fake kubectl 'case "$*" in
  "get namespace "*) [[ -n "${FAKE_NS_EXISTS:-}" ]] || { echo "NotFound" >&2; exit 1; } ;;
  *" get secret "*) [[ -n "${FAKE_SECRET_EXISTS:-}" ]] || { echo "NotFound" >&2; exit 1; } ;;
  "create -f -")
    if [[ "$FAKE_STDIN" == *"kind: Secret"* && -n "${FAKE_CREATE_SECRET_OUTPUT:-}" ]]; then
      printf "%s\n" "$FAKE_CREATE_SECRET_OUTPUT" >&2
      exit "${FAKE_CREATE_SECRET_STATUS:-1}"
    fi ;;
esac
exit 0'
}

@test "ensure_secret creates the namespace first, then the Secret, both labelled" {
  fake_secret_kubectl
  run drive 'ensure_secret demo db-credentials username=admin password=@random'
  [ "$status" -eq 0 ]
  [ "$output" = "created demo/db-credentials" ]
  run grep -nE '^kubectl (create|wait|-n demo get secret)' "$CALLS"
  [[ "${lines[0]}" == *"kubectl create -f -" ]]
  [[ "${lines[1]}" == *"kubectl wait --for=jsonpath={.status.phase}=Active namespace/demo"* ]]
  [[ "${lines[2]}" == *"kubectl -n demo get secret db-credentials" ]]
  [[ "${lines[3]}" == *"kubectl create -f -" ]]
  manifests="$(cat "$KUBECTL_STDIN_LOG")"
  [[ "$manifests" == "apiVersion: v1"*"kind: Namespace"*"name: demo"*"app.kubernetes.io/managed-by: oss-platform"*"---"*"kind: Secret"*"name: db-credentials"*"namespace: demo"*"app.kubernetes.io/managed-by: oss-platform"*'"username": "admin"'*'"password": "'* ]]
}

@test "an existing namespace is neither created nor relabelled" {
  fake_secret_kubectl
  export FAKE_NS_EXISTS=1
  run drive 'ensure_namespace demo'
  [ "$status" -eq 0 ]
  run ! grep -qE '^kubectl (create|label|apply|patch)' "$CALLS"
}

@test "an existing Secret is kept, with no create call" {
  fake_secret_kubectl
  export FAKE_NS_EXISTS=1 FAKE_SECRET_EXISTS=1
  run drive 'ensure_secret demo db-credentials password=@random'
  [ "$status" -eq 0 ]
  [ "$output" = "kept demo/db-credentials" ]
  run ! grep -qE '^kubectl (create|apply|replace|patch)' "$CALLS"
}

@test "an AlreadyExists race is reported as kept" {
  fake_secret_kubectl
  export FAKE_NS_EXISTS=1
  export FAKE_CREATE_SECRET_OUTPUT='Error from server (AlreadyExists): secrets "db-credentials" already exists'
  run drive 'ensure_secret demo db-credentials password=@random'
  [ "$status" -eq 0 ]
  [ "$output" = "kept demo/db-credentials" ]
}

@test "another create error fails without printing the manifest" {
  fake_secret_kubectl
  export FAKE_NS_EXISTS=1 FAKE_CREATE_SECRET_OUTPUT='Error from server (Forbidden): secrets is forbidden'
  run drive 'ensure_secret demo db-credentials password=@random'
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot create Secret demo/db-credentials: Error from server (Forbidden)"* ]]
  [[ "$output" != *password* ]]
}

@test "a generated value reaches kubectl only on stdin" {
  fake_secret_kubectl
  run drive 'ensure_secret demo db-credentials password=@random'
  [ "$status" -eq 0 ]
  value="$(sed -n 's/^  "password": "\(.*\)"$/\1/p' "$KUBECTL_STDIN_LOG")"
  [ "${#value}" -eq 32 ]
  [[ "$output" != *"$value"* ]]
  run ! grep -qF -- "$value" "$CALLS"
  run ! grep -qF -- "$value" "$KUBE_ENV_LOG"
}

@test "a literal with an unsafe character is rejected without being echoed" {
  fake_secret_kubectl
  run drive 'ensure_secret demo db-credentials "password=hunter2!x"'
  [ "$status" -ne 0 ]
  [[ "$output" == *"the value of password has a character outside [A-Za-z0-9._@-]"* ]]
  [[ "$output" != *"hunter2"* ]]
  run ! grep -q '^kubectl' "$CALLS"
}

@test "an invalid namespace, Secret name or key is rejected before any kubectl call" {
  fake_secret_kubectl
  run drive 'ensure_secret Demo s password=@random'
  [ "$status" -ne 0 ]
  run drive 'ensure_secret demo "bad name" password=@random'
  [ "$status" -ne 0 ]
  run drive 'ensure_secret demo s "pass word=@random"'
  [ "$status" -ne 0 ]
  run ! grep -q '^kubectl' "$CALLS"
}

@test "100 generated values have 32 characters and all four classes" {
  run drive 'for i in $(seq 100); do kube_random_value v; printf "%s\n" "$v"; done'
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 100 ]
  for v in "${lines[@]}"; do
    [ "${#v}" -ge 32 ]
    [[ "$v" =~ ^[A-Za-z0-9_-]+$ ]]
    [[ "$v" =~ [A-Z] && "$v" =~ [a-z] && "$v" =~ [0-9] && "$v" =~ [-_] ]]
  done
  [ "$(printf '%s\n' "${lines[@]}" | sort -u | wc -l)" -eq 100 ]
}

@test "the helpers need neither python3 nor jq" {
  fake_secret_kubectl
  minbin="$BATS_TEST_TMPDIR/minbin"
  mkdir -p "$minbin"
  for cmd in bash dirname head tr base64 cat; do
    ln -s "$(command -v "$cmd")" "$minbin/$cmd"
  done
  run env PATH="$BATS_TEST_TMPDIR/bin:$minbin" "$(command -v bash)" -c '
    command -v python3 && exit 9
    command -v jq && exit 9
    source "$REPO_ROOT/scripts/lib/common.sh"
    source "$REPO_ROOT/scripts/lib/kube.sh"
    ensure_secret demo db-credentials password=@random'
  [ "$status" -eq 0 ]
  [ "$output" = "created demo/db-credentials" ]
}

@test "secret_value prints one decoded value" {
  fake kubectl 'printf "%s" "czNjcmV0LXZhbHVl"'
  run drive 'secret_value demo db-credentials password'
  [ "$status" -eq 0 ]
  [ "$output" = "s3cret-value" ]
  grep -qF 'kubectl -n demo get secret db-credentials -o go-template={{index .data "password"}}' "$CALLS"
}

@test "wait_for_http polls until the URL answers, and gives up with its name" {
  fake curl 'n=$(cat "$BATS_TEST_TMPDIR/curls" 2>/dev/null || echo 0); echo $((n + 1)) >"$BATS_TEST_TMPDIR/curls"; ((n >= 1)) || exit 52'
  run drive 'wait_for_http http://127.0.0.1:30000/healthz 5'
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/curls")" -eq 2 ]
  fake curl 'exit 7'
  export KUBE_POLL_INTERVAL=0.2
  run drive 'wait_for_http http://127.0.0.1:30000/healthz 1'
  [ "$status" -ne 0 ]
  [[ "$output" == *"http://127.0.0.1:30000/healthz did not answer within 1s"* ]]
}

# stray_environment_namespaces asks for namespaces with the environment label and without the
# verification label, and keeps those outside the dp-* pattern (add-openchoreo-core D12).
@test "stray_environment_namespaces reports a non-dp namespace with the environment label" {
  fake kubectl 'case "$*" in
  "get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify "*)
    printf "dp-default-smoke-development-79260d10\nstray-test\ndp-default-default-production-86697425\n" ;;
esac'
  run drive 'stray_environment_namespaces'
  [ "$status" -eq 0 ]
  [ "$output" = stray-test ]
}

@test "stray_environment_namespaces leaves verification namespaces to the label selector" {
  fake kubectl 'case "$*" in
  "get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify "*) ;;
  *) echo guardrails-test-production ;;
esac'
  run drive 'stray_environment_namespaces'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -q 'get namespaces -l openchoreo.dev/environment,!oss-platform.dev/verify' "$CALLS"
}

@test "stray_environment_namespaces fails when kubectl fails" {
  fake kubectl 'case "$*" in "get namespaces"*) exit 1 ;; esac'
  run drive 'stray_environment_namespaces'
  [ "$status" -ne 0 ]
}
