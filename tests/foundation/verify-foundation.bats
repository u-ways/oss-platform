#!/usr/bin/env bats
# Tests for scripts/foundation/verify-foundation.sh, run from a scratch checkout with stub
# deploy-probe and delete-probe scripts and fakes that answer like a healthy cluster. Each case
# breaks one answer through a FAKE_* variable.

load ../helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/scripts/foundation" "$CO/platform" "$XDG_STATE_HOME/oss-platform"
  cp "$REPO_ROOT"/scripts/lib/{common,kube,ports,report,tools}.sh "$CO/scripts/lib/"
  cp "$REPO_ROOT/scripts/foundation/verify-foundation.sh" "$CO/scripts/foundation/"
  cp -R "$REPO_ROOT/platform/foundation" "$CO/platform/"
  cp "$REPO_ROOT/versions.env" "$CO/"
  # The stubs exit with FAKE_DEPLOY_PROBE_STATUS and FAKE_DELETE_PROBE_STATUS; a deletion that
  # succeeds also deletes the probe's Secret.
  printf '#!/usr/bin/env bash\necho deploy-probe >>"$CALLS"\nexit "${FAKE_DEPLOY_PROBE_STATUS:-0}"\n' \
    >"$CO/scripts/foundation/deploy-probe.sh"
  printf '#!/usr/bin/env bash\necho delete-probe >>"$CALLS"\n%s\nrm -f "$BATS_TEST_TMPDIR/secret"\n' \
    '[[ "${FAKE_DELETE_PROBE_STATUS:-0}" == 0 ]] || exit "$FAKE_DELETE_PROBE_STATUS"' >"$CO/scripts/foundation/delete-probe.sh"
  chmod +x "$CO/scripts/foundation/deploy-probe.sh" "$CO/scripts/foundation/delete-probe.sh"
  KUBECONFIG_FILE="$XDG_STATE_HOME/oss-platform/kubeconfig"
  printf 'apiVersion: v1\n' >"$KUBECONFIG_FILE"
  chmod 600 "$KUBECONFIG_FILE"

  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  load_versions K3S_IMAGE K3D_PROXY_IMAGE PROBE_IMAGE K3D_VERSION KUBECTL_VERSION HELM_VERSION \
    ARGO_ROLLOUTS_VERSION GATEKEEPER_VERSION OPENCHOREO_VERSION
  export DIGEST="sha256:${K3S_IMAGE##*@sha256:}" PROXY_DIGEST="sha256:${K3D_PROXY_IMAGE##*@sha256:}" PROBE_IMAGE KUBECTL_VERSION
  pinned k3d "$K3D_VERSION" "k3d version v$K3D_VERSION"
  pinned kubectl "$KUBECTL_VERSION" "Client Version: v$KUBECTL_VERSION"
  pinned helm "$HELM_VERSION" "v$HELM_VERSION+g8346aaa"
  pinned kubectl-argo-rollouts "$ARGO_ROLLOUTS_VERSION" "kubectl-argo-rollouts: v$ARGO_ROLLOUTS_VERSION+be8a622"
  pinned gator "$GATEKEEPER_VERSION" "gator version v$GATEKEEPER_VERSION (Feature State: beta)"
  pinned occ "$OPENCHOREO_VERSION" "Client:
  Version:      $OPENCHOREO_VERSION"

  fake docker 'case "$*" in
  "ps -a --filter label=k3d.cluster=oss-platform --format {{.Label \"k3d.role\"}}") printf "loadbalancer\nserver\n" ;;
  "network ls --filter name=^k3d-oss-platform\$ --filter label=app=k3d --format {{.Name}}") echo k3d-oss-platform ;;
  "inspect -f {{.Config.Image}} {{.Image}} k3d-oss-platform-server-0") echo "docker.io/rancher/k3s@x $DIGEST" ;;
  "inspect -f {{.Config.Image}} {{.Image}} k3d-oss-platform-serverlb") echo "ghcr.io/k3d-io/k3d-proxy:x ${FAKE_LB_IMAGE:-$PROXY_DIGEST}" ;;
  "image inspect -f {{join .RepoDigests \" \"}} "*) ;;
  "ps -q --filter label=k3d.cluster=oss-platform") printf "aaa\nbbb\n" ;;
  "inspect -f {{range \$p, \$b := .NetworkSettings.Ports}}"*)
    for row in 6550:6443 8180:8180 8443:8443 19080:19080 19443:19443 11080:11080 11085:11085 3000:30030 3100:30031 30000:30000; do
      ip=127.0.0.1
      [[ "${row%%:*}" != "${FAKE_OPEN_PORT:-}" ]] || ip=0.0.0.0
      printf "%s %s %s/tcp\n" "$ip" "${row%%:*}" "${row##*:}"
    done ;;
  "exec k3d-oss-platform-server-0 cat /etc/machine-id") echo 862a26e9fff447d8914dcf908f008385 ;;
  "ps -a --filter label=k3d.role=registry --format {{.Names}}") ;;
  "exec k3d-oss-platform-server-0 sh -c "*) ;;
  "inspect -f {{(index .NetworkSettings.Networks \"k3d-oss-platform\").IPAddress}} k3d-oss-platform-server-0") echo 172.19.0.2 ;;
esac
exit 0'
  # The pinned kubectl above is a link into the store, so this fake lands in the store too.
  fake kubectl 'case "$*" in
  "version --client") echo "Client Version: v$KUBECTL_VERSION" ;;
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get node k3d-oss-platform-server-0 -o jsonpath={.status.nodeInfo.kubeletVersion}") echo v1.36.6+k3s1 ;;
  "config view --minify -o jsonpath={.clusters[0].cluster.server}") echo https://127.0.0.1:6550 ;;
  "get storageclass local-path "*) echo true ;;
  "get --raw /apis/metrics.k8s.io/v1beta1/nodes") echo "{\"items\":[{\"metadata\":{\"name\":\"k3d-oss-platform-server-0\"}}]}" ;;
  "-n oss-platform-probe get pods -l app.kubernetes.io/name=probe "*) echo "True||$PROBE_IMAGE" ;;
  "-n oss-platform-probe exec deploy/probe -- getent hosts host.k3d.internal") echo "172.19.0.1 host.k3d.internal" ;;
  "-n oss-platform-probe exec deploy/probe -- getent hosts "*) echo "${FAKE_GETENT_IP:-172.19.0.2}  ${*: -1}" ;;
  "-n oss-platform-probe exec deploy/probe -- wget "*host.k3d.internal*) exit 1 ;;
  "-n oss-platform-probe exec deploy/probe -- wget "*) echo "{\"status\":\"OK\"}" ;;
  "get namespace oss-platform-probe") ;;
  "-n oss-platform-probe get secret probe-secret") [[ -f "$BATS_TEST_TMPDIR/secret" ]] || exit 1 ;;
  "create -f -") [[ "$FAKE_STDIN" != *"kind: Secret"* ]] || touch "$BATS_TEST_TMPDIR/secret" ;;
  "-n oss-platform-probe get secret probe-secret -o jsonpath={.metadata.resourceVersion}") echo 4242 ;;
esac
exit 0'
  fake curl 'case "$*" in
  *127.0.0.1:30000*) printf 200 ;;
  *) exit 7 ;;
esac'
  fake ip 'echo "4: wlp3s0    inet 192.168.1.140/24 brd 192.168.1.255 scope global wlp3s0"'
  fake ss 'printf "LISTEN 0 4096 127.0.0.1:30000 0.0.0.0:*\nLISTEN 0 4096 0.0.0.0:22 0.0.0.0:*\n"'
}

# pinned <tool> <version> <output>: a fake tool in the store, linked on PATH
pinned() {
  local dir="$OSS_PLATFORM_HOME/tools/$1/$2"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$3" >"$dir/$1"
  chmod +x "$dir/$1"
  ln -sfn "$dir/$1" "$BATS_TEST_TMPDIR/bin/$1"
}

verify_foundation() {
  "$CO/scripts/foundation/verify-foundation.sh"
}

@test "a healthy foundation passes every check, and the probe is deployed then deleted" {
  run verify_foundation
  [ "$status" -eq 0 ]
  [[ "$output" != *FAIL* ]]
  for name in tools cluster-shape node-version node-image kubeconfig loopback-ports traefik-absent \
    addons machine-id no-registry ghcr-pull host-path non-loopback-refused hairpin-dns hairpin \
    docker-gateway-closed secret-helper; do
    [[ "$output" == *"PASS $name"* ]]
  done
  [[ "$output" == *"17 passed, 0 failed"* ]]
  [ "$(grep -E '^(deploy|delete)-probe$' "$CALLS")" = "$(printf 'delete-probe\ndeploy-probe\ndelete-probe')" ]
}

@test "a port published on 0.0.0.0 fails the loopback check with the port, and the run exits non-zero" {
  export FAKE_OPEN_PORT=3000
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL loopback-ports: port 3000 (30030/tcp) is published on 0.0.0.0, not 127.0.0.1"* ]]
  [ "$(tail -n1 "$CALLS")" = delete-probe ]
}

@test "a load balancer that runs another k3d-proxy digest fails node-image and names both" {
  export FAKE_LB_IMAGE=sha256:0000000000000000000000000000000000000000000000000000000000000000
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL node-image: the load balancer k3d-oss-platform-serverlb runs ghcr.io/k3d-io/k3d-proxy:x ($FAKE_LB_IMAGE), not $K3D_PROXY_IMAGE; run \`just delete-cluster\`, then \`just create-cluster\`"* ]]
}

@test "a getent answer other than the server node's IP fails hairpin-dns" {
  export FAKE_GETENT_IP=127.0.0.1
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *'FAIL hairpin-dns: probe.openchoreo.localhost resolves to "127.0.0.1" in the probe, not the server node 172.19.0.2'* ]]
}

@test "no hairpin command line uses curl" {
  run verify_foundation
  [ "$status" -eq 0 ]
  grep -q '^kubectl -n oss-platform-probe exec deploy/probe -- wget -q -O- -T 5 http://probe.openchoreo.localhost:30000/healthz$' "$CALLS"
  grep -q '^kubectl -n oss-platform-probe exec deploy/probe -- getent hosts probe.openchoreoapis.localhost$' "$CALLS"
  run grep 'exec deploy/probe' "$CALLS"
  [ "${#lines[@]}" -ge 6 ]
  [[ "$output" != *curl* ]]
}

@test "a probe that does not start fails the checks that need it, and is still deleted" {
  export FAKE_DEPLOY_PROBE_STATUS=1
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL ghcr-pull: the probe did not start"* ]]
  [[ "$output" == *"FAIL hairpin: the probe did not start"* ]]
  [ "$(tail -n1 "$CALLS")" = delete-probe ]
}

@test "a probe Secret left by an earlier run is removed first, so secret-helper still passes" {
  touch "$BATS_TEST_TMPDIR/secret"
  run verify_foundation
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS secret-helper"* ]]
}

@test "a leftover probe that cannot be deleted fails the probe checks, and nothing is deployed" {
  export FAKE_DELETE_PROBE_STATUS=1
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL ghcr-pull: the probe did not start"* ]]
  run ! grep -q '^deploy-probe' "$CALLS"
}

@test "a missing cluster stops the run before anything is deployed" {
  rm "$KUBECONFIG_FILE"
  run verify_foundation
  [ "$status" -eq 1 ]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -q '^deploy-probe' "$CALLS"
}

@test "rows are written for the aggregate verify when VERIFY_ROWS is set" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  run verify_foundation
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$VERIFY_ROWS")" -eq 17 ]
  [ "$(jq -r 'select(.status != "pass") | .check' "$VERIFY_ROWS")" = "" ]
}
