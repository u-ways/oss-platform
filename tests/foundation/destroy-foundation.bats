#!/usr/bin/env bats
# Tests for scripts/foundation/destroy-foundation.sh, run from a scratch checkout with a stub
# delete-cluster and a fake docker whose images live in $FAKE_IMAGES ("<id> <ref> <ref>…" lines) and
# whose containers live in $FAKE_CONTAINERS ("<name> <image id>" lines).

load ../helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/scripts/foundation" "$CO/platform" "$CO/.tools/bin"
  cp "$REPO_ROOT"/scripts/lib/{common,kube,ports,report}.sh "$CO/scripts/lib/"
  cp "$REPO_ROOT/scripts/foundation/destroy-foundation.sh" "$CO/scripts/foundation/"
  cp -R "$REPO_ROOT/platform/foundation" "$CO/platform/"
  cp "$REPO_ROOT/versions.env" "$CO/"
  # The stub writes a row of its own whenever VERIFY_ROWS reaches it.
  printf '#!/usr/bin/env bash\necho delete-cluster >>"$CALLS"\n[[ -z "${VERIFY_ROWS:-}" ]] || echo "{\\"check\\":\\"nested\\"}" >>"$VERIFY_ROWS"\nexit "${FAKE_DELETE_STATUS:-0}"\n' >"$CO/scripts/foundation/delete-cluster.sh"
  chmod +x "$CO/scripts/foundation/delete-cluster.sh"
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  load_versions K3S_IMAGE K3D_VERSION K3D_PROXY_IMAGE K3D_TOOLS_IMAGE
  DIGEST="sha256:${K3S_IMAGE##*@sha256:}"
  PROXY_DIGEST="sha256:${K3D_PROXY_IMAGE##*@sha256:}"
  TOOLS_DIGEST="sha256:${K3D_TOOLS_IMAGE##*@sha256:}"
  export FAKE_IMAGES="$BATS_TEST_TMPDIR/images" FAKE_CONTAINERS="$BATS_TEST_TMPDIR/containers"
  {
    printf '%s rancher/k3s@%s\n' "$DIGEST" "$DIGEST"
    printf '%s ghcr.io/k3d-io/k3d-proxy:%s ghcr.io/k3d-io/k3d-proxy@%s\n' "$PROXY_DIGEST" "$K3D_VERSION" "$PROXY_DIGEST"
    printf '%s ghcr.io/k3d-io/k3d-tools:%s ghcr.io/k3d-io/k3d-tools@%s\n' "$TOOLS_DIGEST" "$K3D_VERSION" "$TOOLS_DIGEST"
    printf 'sha256:dddd kindest/node@sha256:eeee\n'
  } >"$FAKE_IMAGES"
  : >"$FAKE_CONTAINERS"
  fake docker 'case "$1 $2" in
  "image inspect")
    ref="${*: -1}"
    line="$(grep -F -e "$ref " -e " $ref" "$FAKE_IMAGES" | head -n1)"
    [[ "$ref" != *"@sha256:"* ]] || line="$(grep -F "@${ref##*@}" "$FAKE_IMAGES" | head -n1)"
    if [[ -z "$line" ]]; then echo "Error response from daemon: No such image: $ref" >&2; exit 1; fi
    if [[ "$*" == *".RepoTags"* ]]; then printf "%s \n" "${line#* }"; else printf "%s\n" "${line%% *}"; fi ;;
  "ps -a") cut -d" " -f1 "$FAKE_CONTAINERS" ;;
  "inspect -f") grep "^${*: -1} " "$FAKE_CONTAINERS" | sed "s|^|/|" ;;
  "rmi "*)
    ref="$2"
    grep -vF " $ref" "$FAKE_IMAGES" >"$FAKE_IMAGES.new" || true
    mv "$FAKE_IMAGES.new" "$FAKE_IMAGES" ;;
esac
exit 0'
  fake ss
  STATE="$XDG_STATE_HOME/oss-platform"
  mkdir -p "$STATE"
  : >"$STATE/server.lock"
  printf 'apiVersion: v1\n' >"$STATE/kubeconfig"
  for tool in just k3d kubectl helm kubectl-argo-rollouts gator occ; do
    mkdir -p "$OSS_PLATFORM_HOME/tools/$tool/1.0.0"
    printf '#!/bin/sh\n' >"$OSS_PLATFORM_HOME/tools/$tool/1.0.0/$tool"
    chmod +x "$OSS_PLATFORM_HOME/tools/$tool/1.0.0/$tool"
    mkdir -p "$HOME/.local/bin"
    ln -s "$OSS_PLATFORM_HOME/tools/$tool/1.0.0/$tool" "$CO/.tools/bin/$tool"
    ln -s "$OSS_PLATFORM_HOME/tools/$tool/1.0.0/$tool" "$HOME/.local/bin/$tool"
  done
}

destroy() {
  "$CO/scripts/foundation/destroy-foundation.sh" "$@"
}

@test "it deletes the cluster, the pinned images and the state, and keeps the tools" {
  run destroy
  [ "$status" -eq 0 ]
  [ "$(head -n1 "$CALLS")" = "delete-cluster" ]
  [[ "$output" == *"PASS cluster"*"PASS listeners"*"PASS image rancher/k3s"*"PASS image ghcr.io/k3d-io/k3d-proxy"*"PASS image ghcr.io/k3d-io/k3d-tools"*"PASS state"* ]]
  [[ "$output" == *"SKIP tools: kept k3d kubectl helm kubectl-argo-rollouts gator occ; rerun with --tools to remove them"* ]]
  [ "$(cut -d' ' -f2 "$FAKE_IMAGES")" = "kindest/node@sha256:eeee" ]
  [ ! -e "$STATE/kubeconfig" ]
  [ -e "$STATE/server.lock" ]
  [ -x "$OSS_PLATFORM_HOME/tools/kubectl/1.0.0/kubectl" ]
}

@test "the k3s image, which has no tag, is removed by its digest reference" {
  run destroy
  [ "$status" -eq 0 ]
  grep -qx "docker rmi rancher/k3s@$DIGEST" "$CALLS"
  run ! grep -q '^docker rmi kindest' "$CALLS"
}

@test "an image still used by a stopped container is kept and names the container" {
  printf 'oss-old-tools %s\n' "$TOOLS_DIGEST" >"$FAKE_CONTAINERS"
  run destroy
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN image ghcr.io/k3d-io/k3d-tools: kept $K3D_TOOLS_IMAGE: used by container(s) oss-old-tools"* ]]
  grep -q 'k3d-tools' "$FAKE_IMAGES"
}

@test "an image that is not there counts as PASS" {
  printf 'sha256:dddd kindest/node@sha256:eeee\n' >"$FAKE_IMAGES"
  run destroy
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS image rancher/k3s"*"PASS image ghcr.io/k3d-io/k3d-proxy"*"PASS image ghcr.io/k3d-io/k3d-tools"* ]]
  run ! grep -q '^docker rmi' "$CALLS"
}

@test "with --tools the six store directories and their links go, just and foreign files stay" {
  rm "$HOME/.local/bin/kubectl"
  printf 'my own kubectl\n' >"$HOME/.local/bin/kubectl"
  run destroy --tools
  [ "$status" -eq 0 ]
  for tool in k3d kubectl helm kubectl-argo-rollouts gator occ; do
    [ ! -e "$OSS_PLATFORM_HOME/tools/$tool" ]
    [ ! -L "$CO/.tools/bin/$tool" ]
  done
  [[ "$output" == *"WARN tool kubectl: removed from the store; kept $HOME/.local/bin/kubectl, which oss-platform did not install"* ]]
  [ "$(cat "$HOME/.local/bin/kubectl")" = "my own kubectl" ]
  [ ! -L "$HOME/.local/bin/helm" ]
  [ -x "$OSS_PLATFORM_HOME/tools/just/1.0.0/just" ]
  [ -L "$HOME/.local/bin/just" ]
  [ -L "$CO/.tools/bin/just" ]
}

@test "no removal touches an object outside the foundation's filters" {
  run destroy --tools
  [ "$status" -eq 0 ]
  run grep -E '^docker (rmi|rm|volume rm|network rm|system|image prune|container prune)' "$CALLS"
  for line in "${lines[@]}"; do
    case "$line" in
      "docker rmi rancher/k3s@$DIGEST" | "docker rmi ghcr.io/k3d-io/k3d-proxy:$K3D_VERSION" | "docker rmi ghcr.io/k3d-io/k3d-tools:$K3D_VERSION") ;;
      "docker rmi ghcr.io/k3d-io/k3d-proxy@$PROXY_DIGEST" | "docker rmi ghcr.io/k3d-io/k3d-tools@$TOOLS_DIGEST") ;;
      *) false ;;
    esac
  done
  [ "${#lines[@]}" -eq 5 ]
}

@test "with VERIFY_ROWS set, delete-cluster's own checks do not become rows" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  run destroy
  [ "$status" -eq 0 ]
  [ "$(jq -r .check "$VERIFY_ROWS" | paste -sd' ' -)" = "cluster listeners image rancher/k3s image ghcr.io/k3d-io/k3d-proxy image ghcr.io/k3d-io/k3d-tools state tools" ]
}

@test "a failed cluster deletion fails the run" {
  export FAKE_DELETE_STATUS=1
  run destroy
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL cluster"* ]]
}

@test "an unknown argument is rejected" {
  run destroy --everything
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: destroy-foundation.sh [--tools]"* ]]
}
