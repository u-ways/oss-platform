#!/usr/bin/env bash
# Check the whole foundation layer against the live cluster (design D14). A [server] recipe:
# it runs on the server. It first deletes any probe an earlier run left behind, then deploys a
# fresh one, and deletes it on exit, also after a failure or an interrupt. The hairpin checks run busybox wget and getent inside the probe,
# never curl, because curl answers *.localhost with the pod's own loopback.
#
# Usage: scripts/foundation/verify-foundation.sh
# Environment: VERIFY_ROWS (see scripts/lib/report.sh)
# Output: one PASS or FAIL line per check, then a summary.
# Exit codes: 0 every check passed; 1 a check failed or the cluster is missing; 130 or 143
#   when interrupted.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/tools.sh
source "$ROOT/scripts/lib/tools.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

FOUNDATION_TOOLS=(k3d kubectl helm kubectl-argo-rollouts gator occ)
PROBE_NS=oss-platform-probe
PROBE_HOSTS=(probe.openchoreo.localhost probe.openchoreoapis.localhost)
FIX="run \`just create-cluster\`"

load_versions K3S_IMAGE K3D_PROXY_IMAGE PROBE_IMAGE K3D_VERSION KUBECTL_VERSION HELM_VERSION \
  ARGO_ROLLOUTS_VERSION GATEKEEPER_VERSION OPENCHOREO_VERSION
ports_load || die "the port registry is malformed (see above)"
require_cluster

PROBE_PORT="$(ports_field probe server)"
PROBE_NODE_PORT="$(ports_field probe node)"
API_URL="$(ports_field kube-api url)"

cleanup() {
  "$ROOT/scripts/foundation/delete-probe.sh" >/dev/null 2>&1 ||
    warn "could not delete the namespace $PROBE_NS; run \`just delete-probe\`"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A fresh namespace: a probe Secret or a terminating namespace left by an earlier run's failed
# clean-up would otherwise skew the checks.
PROBE_DEPLOY="$("$ROOT/scripts/foundation/delete-probe.sh" 2>&1 && "$ROOT/scripts/foundation/deploy-probe.sh" 2>&1)" &&
  PROBE_DEPLOYED=1 || PROBE_DEPLOYED=0

# probe_exec <command…>: run a command in the probe pod
probe_exec() {
  kubectl -n "$PROBE_NS" exec deploy/probe -- "$@"
}

need_probe() {
  ((PROBE_DEPLOYED)) && return 0
  printf 'the probe did not start: %s\n' "${PROBE_DEPLOY##*$'\n'}"
  return 1
}

check_tools() {
  local tool status=0
  for tool in "${FOUNDATION_TOOLS[@]}"; do
    pinned_tool_check "$tool" || status=1
  done
  return "$status"
}

check_cluster_shape() {
  local roles servers agents lbs
  roles="$(docker ps -a --filter "label=k3d.cluster=$CLUSTER_NAME" --format '{{.Label "k3d.role"}}')"
  servers="$(grep -cx server <<<"$roles" || true)"
  agents="$(grep -cx agent <<<"$roles" || true)"
  lbs="$(grep -cx loadbalancer <<<"$roles" || true)"
  if [[ "$servers $agents $lbs" != "1 0 1" ]]; then
    printf 'expected 1 server, 0 agents and 1 load balancer; found %s, %s and %s; %s\n' "$servers" "$agents" "$lbs" "$FIX"
    return 1
  fi
  [[ -n "$(cluster_network)" ]] || {
    printf 'the network %s is missing; %s\n' "$CLUSTER_NETWORK" "$FIX"
    return 1
  }
}

check_node_version() {
  local tag want got
  tag="${K3S_IMAGE%@*}"
  tag="${tag##*:}"
  want="${tag/-k3s/+k3s}"
  got="$(kubectl get node "$SERVER_NODE" -o 'jsonpath={.status.nodeInfo.kubeletVersion}')"
  [[ "$got" == "$want" ]] || {
    printf 'the node runs Kubernetes %s, not %s from K3S_IMAGE\n' "$got" "$want"
    return 1
  }
}

check_node_image() {
  local status=0 fix="run \`just delete-cluster\`, then \`just create-cluster\`"
  if ! node_image_matches; then
    printf 'the node runs %s, not %s; %s\n' "$NODE_IMAGE" "$K3S_IMAGE" "$fix"
    status=1
  fi
  if ! container_image_matches "$LB_NODE" "$K3D_PROXY_IMAGE"; then
    printf 'the load balancer %s runs %s, not %s; %s\n' "$LB_NODE" "$CONTAINER_IMAGE" "$K3D_PROXY_IMAGE" "$fix"
    status=1
  fi
  return "$status"
}

check_kubeconfig() {
  local mode context server status=0
  mode="$(stat -c %a "$KUBECONFIG_FILE")"
  context="$(kubectl config current-context)"
  server="$(kubectl config view --minify -o 'jsonpath={.clusters[0].cluster.server}')"
  if [[ "$mode" != 600 ]]; then
    printf '%s has mode %s, not 600\n' "$KUBECONFIG_FILE" "$mode"
    status=1
  fi
  if [[ "$context" != "$KUBE_CONTEXT" || "$server" != "$API_URL" ]]; then
    printf '%s has context %s and server %s; expected %s and %s\n' "$KUBECONFIG_FILE" "$context" "$server" "$KUBE_CONTEXT" "$API_URL"
    status=1
  fi
  if [[ -f "$HOME/.kube/config" ]] && grep -q "$CLUSTER_NAME" "$HOME/.kube/config"; then
    printf '%s mentions %s; the platform uses only its own kubeconfig\n' "$HOME/.kube/config" "$CLUSTER_NAME"
    status=1
  fi
  return "$status"
}

check_loopback_ports() {
  local ids=() ip port target status=0 published=() want=() address
  mapfile -t ids < <(docker ps -q --filter "label=k3d.cluster=$CLUSTER_NAME")
  ((${#ids[@]} > 0)) || {
    printf 'no running container of the %s cluster\n' "$CLUSTER_NAME"
    return 1
  }
  while read -r ip port target; do
    [[ -n "$port" ]] || continue
    published+=("$port")
    if [[ "$ip" != 127.0.0.1 ]]; then
      printf 'port %s (%s) is published on %s, not 127.0.0.1\n' "$port" "$target" "${ip:-all interfaces}"
      status=1
    fi
  done < <(docker inspect -f '{{range $p, $b := .NetworkSettings.Ports}}{{range $b}}{{.HostIp}} {{.HostPort}} {{$p}}{{"\n"}}{{end}}{{end}}' "${ids[@]}")
  mapfile -t want < <(ports_rows | cut -f2 | sort -n)
  mapfile -t published < <(printf '%s\n' "${published[@]}" | sort -nu)
  if [[ "${published[*]}" != "${want[*]}" ]]; then
    printf 'the published host ports (%s) differ from the registry (%s)\n' "${published[*]}" "${want[*]}"
    status=1
  fi
  while read -r address; do
    port="${address##*:}"
    [[ " ${want[*]} " == *" $port "* && "$address" != 127.0.0.1:* ]] || continue
    printf 'port %s listens on %s, not only on 127.0.0.1\n' "$port" "$address"
    status=1
  done < <(ss -ltnH 2>/dev/null | awk '{ print $4 }')
  return "$status"
}

check_traefik_absent() {
  local found
  found="$( {
    kubectl get helmcharts.helm.cattle.io -A -o name 2>/dev/null || true
    kubectl get deployments,services -A -o name
    kubectl get ingressclasses -o name
  } | grep -i traefik || true)"
  [[ -z "$found" ]] || {
    printf 'Traefik is installed: %s\n' "${found//$'\n'/ }"
    return 1
  }
}

check_addons() {
  local default
  kubectl -n kube-system wait --for=condition=Available --timeout=60s \
    deployment/coredns deployment/local-path-provisioner deployment/metrics-server >/dev/null || {
    printf 'coredns, local-path-provisioner and metrics-server are not all Available; %s\n' "$FIX"
    return 1
  }
  default="$(kubectl get storageclass local-path -o 'jsonpath={.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' 2>/dev/null || true)"
  [[ "$default" == true ]] || {
    printf 'local-path is not the default StorageClass\n'
    return 1
  }
  kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes | grep -qF "\"name\":\"$SERVER_NODE\"" || {
    printf 'the metrics API does not list %s\n' "$SERVER_NODE"
    return 1
  }
}

check_machine_id() {
  local id
  id="$(docker exec "$SERVER_NODE" cat /etc/machine-id 2>/dev/null || true)"
  [[ "$id" =~ ^[0-9a-f]{32}$ ]] || {
    printf '/etc/machine-id in the node is "%s", not 32 hex characters; %s\n' "$id" "$FIX"
    return 1
  }
}

check_no_registry() {
  local registries mirrors
  registries="$(docker ps -a --filter label=k3d.role=registry --format '{{.Names}}' | paste -sd' ' -)"
  [[ -z "$registries" ]] || {
    printf 'registry containers exist: %s (ADR 005)\n' "$registries"
    return 1
  }
  mirrors="$(docker exec "$SERVER_NODE" sh -c 'cat /etc/rancher/k3s/registries.yaml 2>/dev/null' | grep -E '^[[:space:]]*mirrors:' || true)"
  [[ -z "$mirrors" ]] || {
    printf 'the node has a registry mirror in /etc/rancher/k3s/registries.yaml (ADR 005)\n'
    return 1
  }
}

check_ghcr_pull() {
  local pods
  need_probe || return 1
  pods="$(kubectl -n "$PROBE_NS" get pods -l app.kubernetes.io/name=probe \
    -o 'jsonpath={range .items[*]}{.status.conditions[?(@.type=="Ready")].status}|{.spec.imagePullSecrets}|{.spec.containers[0].image}{"\n"}{end}')"
  [[ "$pods" == "True||$PROBE_IMAGE" ]] || {
    printf 'the probe pod is not Ready from %s without pull secrets (status|pull secrets|image: %s)\n' "$PROBE_IMAGE" "${pods//$'\n'/; }"
    return 1
  }
}

check_host_path() {
  local code
  need_probe || return 1
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$PROBE_PORT/healthz" 2>&1 || true)"
  [[ "$code" == 200 ]] || {
    printf 'http://127.0.0.1:%s/healthz answered %s, not 200\n' "$PROBE_PORT" "$code"
    return 1
  }
}

check_non_loopback_refused() {
  local ip
  need_probe || return 1
  ip="$(ip -4 -o addr show scope global 2>/dev/null | awk '{ print $4 }' | cut -d/ -f1 | head -n1)"
  [[ -n "$ip" ]] || {
    printf 'no global IPv4 address to try\n'
    return 1
  }
  if curl -sS -o /dev/null --max-time 5 "http://$ip:$PROBE_PORT/healthz" 2>/dev/null; then
    printf 'the probe answers on %s:%s; registry ports must bind 127.0.0.1 only\n' "$ip" "$PROBE_PORT"
    return 1
  fi
}

check_hairpin_dns() {
  local node_ip name got status=0
  need_probe || return 1
  node_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$CLUSTER_NETWORK\").IPAddress}}" "$SERVER_NODE")"
  for name in "${PROBE_HOSTS[@]}"; do
    got="$(probe_exec getent hosts "$name" 2>/dev/null | awk 'NR == 1 { print $1 }' || true)"
    if [[ "$got" != "$node_ip" ]]; then
      printf '%s resolves to "%s" in the probe, not the server node %s; %s\n' "$name" "$got" "$node_ip" "$FIX"
      status=1
    fi
  done
  return "$status"
}

check_hairpin() {
  local name status=0
  need_probe || return 1
  for name in "${PROBE_HOSTS[@]}"; do
    if ! probe_exec wget -q -O- -T 5 "http://$name:$PROBE_NODE_PORT/healthz" >/dev/null 2>&1; then
      printf 'wget http://%s:%s/healthz failed in the probe; %s\n' "$name" "$PROBE_NODE_PORT" "$FIX"
      status=1
    fi
  done
  return "$status"
}

check_docker_gateway_closed() {
  need_probe || return 1
  if [[ -z "$(probe_exec getent hosts host.k3d.internal 2>/dev/null || true)" ]]; then
    printf 'host.k3d.internal does not resolve in the probe; %s\n' "$FIX"
    return 1
  fi
  if probe_exec wget -q -O- -T 5 "http://host.k3d.internal:$PROBE_NODE_PORT/healthz" >/dev/null 2>&1; then
    printf 'the probe answers through host.k3d.internal:%s, the Docker gateway; host ports must bind 127.0.0.1 only\n' "$PROBE_NODE_PORT"
    return 1
  fi
}

check_secret_helper() {
  local first second before after
  need_probe || return 1
  first="$(ensure_secret "$PROBE_NS" probe-secret password=@random)"
  before="$(kubectl -n "$PROBE_NS" get secret probe-secret -o 'jsonpath={.metadata.resourceVersion}')"
  second="$(ensure_secret "$PROBE_NS" probe-secret password=@random)"
  after="$(kubectl -n "$PROBE_NS" get secret probe-secret -o 'jsonpath={.metadata.resourceVersion}')"
  if [[ "$first" != "created $PROBE_NS/probe-secret" || "$second" != "kept $PROBE_NS/probe-secret" || "$before" != "$after" ]]; then
    printf 'ensure_secret said "%s" then "%s", with resourceVersion %s then %s\n' "$first" "$second" "$before" "$after"
    return 1
  fi
}

check tools check_tools
check cluster-shape check_cluster_shape
check node-version check_node_version
check node-image check_node_image
check kubeconfig check_kubeconfig
check loopback-ports check_loopback_ports
check traefik-absent check_traefik_absent
check addons check_addons
check machine-id check_machine_id
check no-registry check_no_registry
check ghcr-pull check_ghcr_pull
check host-path check_host_path
check non-loopback-refused check_non_loopback_refused
check hairpin-dns check_hairpin_dns
check hairpin check_hairpin
check docker-gateway-closed check_docker_gateway_closed
check secret-helper check_secret_helper
report_exit
