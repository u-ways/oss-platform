# shellcheck shell=bash
# Helpers for scripts that talk to the platform cluster (design D5, D8, D11). Source it after
# common.sh, and only from scripts that use the cluster: sourcing it points KUBECONFIG and
# HELM_KUBECONTEXT at the platform cluster, whatever the caller exported, so a recipe can never
# act on another cluster. It sets no shell options.
#
#   CLUSTER_NAME, KUBE_CONTEXT       oss-platform, k3d-oss-platform
#   SERVER_NODE, LB_NODE             the k3d server and load balancer containers (and node name)
#   CLUSTER_NETWORK                  the cluster's Docker network, k3d-oss-platform
#   OSS_STATE_DIR                    ${XDG_STATE_HOME:-~/.local/state}/oss-platform
#   KUBECONFIG_FILE                  the dedicated kubeconfig in OSS_STATE_DIR
#   KUBE_WAIT_TIMEOUT                seconds the waits allow (default 180)
#   KUBE_POLL_INTERVAL               seconds between polls (default 2; tests set 0)
#
#   require_cluster                  die with "run `just create-cluster`" unless the kubeconfig
#                                    exists, its context is k3d-oss-platform, the API answers
#                                    /readyz with ok, and the only node is SERVER_NODE
#   wait_for_deployments <ns> <name>…
#                                    poll until the Deployments exist, then wait until they are
#                                    Available, all within KUBE_WAIT_TIMEOUT
#   ensure_namespace <ns>            create the namespace, labelled managed-by oss-platform, if
#                                    it is missing, and wait until it is Active; an existing
#                                    namespace is left as it is
#   ensure_secret <ns> <name> <key>=<literal>|<key>=@random…
#                                    create the Secret if it does not exist yet, never change
#                                    one that does; @random is 32 characters of [A-Za-z0-9_-]
#                                    with all four classes; literals are [A-Za-z0-9._@-]+. Values
#                                    reach kubectl only on stdin. Prints "created <ns>/<name>"
#                                    or "kept <ns>/<name>", never a value
#   secret_value <ns> <name> <key>   print one decoded value on stdout, for a pipe

# shellcheck disable=SC2034 # the constants are used by the scripts that source this file
{
  CLUSTER_NAME=oss-platform
  KUBE_CONTEXT="k3d-$CLUSTER_NAME"
  SERVER_NODE="k3d-$CLUSTER_NAME-server-0"
  LB_NODE="k3d-$CLUSTER_NAME-serverlb"
  CLUSTER_NETWORK="k3d-$CLUSTER_NAME"
  OSS_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/oss-platform"
  KUBECONFIG_FILE="$OSS_STATE_DIR/kubeconfig"
  KUBE_WAIT_TIMEOUT="${KUBE_WAIT_TIMEOUT:-180}"
  KUBE_POLL_INTERVAL="${KUBE_POLL_INTERVAL:-2}"
}
export KUBECONFIG="$KUBECONFIG_FILE" HELM_KUBECONTEXT="$KUBE_CONTEXT"

require_cluster() {
  local hint="run \`just create-cluster\`" context ready nodes
  [[ -f "$KUBECONFIG_FILE" ]] ||
    die "no kubeconfig at $KUBECONFIG_FILE, so the $CLUSTER_NAME cluster does not exist here; $hint"
  context="$(kubectl config current-context 2>/dev/null)" || context=""
  [[ "$context" == "$KUBE_CONTEXT" ]] ||
    die "the current context of $KUBECONFIG_FILE is '$context', not $KUBE_CONTEXT; $hint"
  ready="$(kubectl get --raw /readyz --request-timeout=10s 2>/dev/null)" || ready=""
  [[ "$ready" == ok ]] ||
    die "the Kubernetes API of the $CLUSTER_NAME cluster is not ready; $hint"
  nodes="$(kubectl get nodes -o name --request-timeout=10s 2>/dev/null)" || nodes=""
  [[ "$nodes" == "node/$SERVER_NODE" ]] ||
    die "the cluster behind $KUBECONFIG_FILE is not $CLUSTER_NAME (nodes: ${nodes//$'\n'/ }); $hint"
}

wait_for_deployments() {
  local ns=$1 name left deadline=$((SECONDS + KUBE_WAIT_TIMEOUT)) targets=()
  shift
  for name in "$@"; do
    until kubectl -n "$ns" get deployment "$name" >/dev/null 2>&1; do
      ((SECONDS < deadline)) || die "deployment $ns/$name did not appear within ${KUBE_WAIT_TIMEOUT}s"
      sleep "$KUBE_POLL_INTERVAL"
    done
    targets+=("deployment/$name")
  done
  left=$((deadline - SECONDS))
  ((left > 0)) || left=1
  kubectl -n "$ns" wait --for=condition=Available --timeout="${left}s" "${targets[@]}" >/dev/null ||
    die "deployments in $ns did not become Available within ${KUBE_WAIT_TIMEOUT}s: ${targets[*]}"
}

MANAGED_BY_LABEL="app.kubernetes.io/managed-by: oss-platform"

ensure_namespace() {
  local ns=$1 out
  _kube_dns_label "$ns" || die "ensure_namespace: '$ns' is not a valid namespace name"
  kubectl get namespace "$ns" >/dev/null 2>&1 && return 0
  if ! out="$(printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: %s\n  labels:\n    %s\n' \
    "$ns" "$MANAGED_BY_LABEL" | kubectl create -f - 2>&1)" && [[ "$out" != *AlreadyExists* ]]; then
    die "cannot create namespace $ns: $out"
  fi
  kubectl wait --for=jsonpath='{.status.phase}'=Active "namespace/$ns" --timeout="${KUBE_WAIT_TIMEOUT}s" >/dev/null ||
    die "namespace $ns did not become Active within ${KUBE_WAIT_TIMEOUT}s"
}

# _kube_dns_label <name>: a DNS-1123 label (namespaces)
_kube_dns_label() {
  [[ ${#1} -le 63 && "$1" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]
}

# _kube_dns_subdomain <name>: a DNS-1123 subdomain (Secret names)
_kube_dns_subdomain() {
  [[ ${#1} -le 253 && "$1" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$ ]]
}

# kube_random_value <variable>: set the variable to 32 characters of [A-Za-z0-9_-] holding an
# upper-case letter, a lower-case letter, a digit and "-" or "_". head reads a fixed amount, so
# no pipe is cut short under pipefail; the value never appears in an argument list.
kube_random_value() {
  local raw value
  while :; do
    raw="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9_-')"
    value="${raw:0:32}"
    ((${#value} == 32)) || continue
    [[ "$value" =~ [[:upper:]] && "$value" =~ [[:lower:]] && "$value" =~ [[:digit:]] && "$value" =~ [-_] ]] && break
  done
  printf -v "$1" '%s' "$value"
}

ensure_secret() {
  local ns=$1 name=$2 pair key value out i
  local keys=() values=()
  shift 2 || die "usage: ensure_secret <namespace> <name> <key>=<literal>|<key>=@random…"
  (($# > 0)) || die "usage: ensure_secret <namespace> <name> <key>=<literal>|<key>=@random…"
  _kube_dns_label "$ns" || die "ensure_secret: '$ns' is not a valid namespace name"
  _kube_dns_subdomain "$name" || die "ensure_secret: '$name' is not a valid Secret name"
  for pair in "$@"; do
    key="${pair%%=*}"
    [[ "$pair" == *=* && "$key" =~ ^[-._a-zA-Z0-9]+$ ]] ||
      die "ensure_secret $ns/$name: each argument must be <key>=<literal> or <key>=@random, with a key of [-._a-zA-Z0-9]"
    value="${pair#*=}"
    if [[ "$value" != @random && ! "$value" =~ ^[A-Za-z0-9._@-]+$ ]]; then
      die "ensure_secret $ns/$name: the value of $key has a character outside [A-Za-z0-9._@-]; use @random for a secret"
    fi
    keys+=("$key")
    values+=("$value")
  done

  ensure_namespace "$ns"
  if kubectl -n "$ns" get secret "$name" >/dev/null 2>&1; then
    printf 'kept %s/%s\n' "$ns" "$name"
    return 0
  fi
  for i in "${!values[@]}"; do
    if [[ "${values[$i]}" == @random ]]; then
      kube_random_value "values[$i]"
    fi
  done
  # printf is a builtin, so the values reach kubectl only through the pipe: no argv, no file.
  if ! out="$( {
    printf 'apiVersion: v1\nkind: Secret\ntype: Opaque\nmetadata:\n  name: %s\n  namespace: %s\n  labels:\n    %s\nstringData:\n' \
      "$name" "$ns" "$MANAGED_BY_LABEL"
    for i in "${!keys[@]}"; do
      printf '  "%s": "%s"\n' "${keys[$i]}" "${values[$i]}"
    done
  } | kubectl create -f - 2>&1)"; then
    if [[ "$out" == *AlreadyExists* ]]; then
      printf 'kept %s/%s\n' "$ns" "$name"
      return 0
    fi
    die "cannot create Secret $ns/$name: ${out%%$'\n'*}"
  fi
  printf 'created %s/%s\n' "$ns" "$name"
}

secret_value() {
  local ns=$1 name=$2 key=$3 encoded
  [[ "$key" =~ ^[-._a-zA-Z0-9]+$ ]] || die "secret_value: '$key' is not a valid key"
  encoded="$(kubectl -n "$ns" get secret "$name" -o "go-template={{index .data \"$key\"}}")" ||
    die "cannot read Secret $ns/$name"
  [[ -n "$encoded" && "$encoded" != "<no value>" ]] || die "Secret $ns/$name has no key $key"
  printf '%s' "$encoded" | base64 -d
}
