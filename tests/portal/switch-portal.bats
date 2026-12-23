load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  state="$XDG_STATE_HOME/oss-platform"
  mkdir -p scripts/{lib,portal,openchoreo} "$state" blobs/sha256
  touch "$state/kubeconfig"
  cp "$REPO_ROOT/scripts/lib/"{common,kube}.sh scripts/lib/
  cp "$REPO_ROOT/scripts/openchoreo/lib.sh" scripts/openchoreo/
  cp "$REPO_ROOT/scripts/portal/switch-portal.sh" scripts/portal/
  cp "$REPO_ROOT/versions.env" .
  version="$(sed -n 's/^OPENCHOREO_VERSION=//p' versions.env)"
  export STOCK="ghcr.io/openchoreo/openchoreo-ui:v$version" KUBE_WAIT_TIMEOUT=0
  tag="$(printf '%064d' 1)"
  export TARGET="localhost/oss-platform/portal:$tag"
  config="$(printf 'fixture' | sha256sum | cut -d' ' -f1)"
  export IMAGE_ID="sha256:$config"
  printf 'fixture' >"blobs/sha256/$config"
  printf '[{"Config":"blobs/sha256/%s","RepoTags":["%s"]}]' "$config" "$TARGET" >manifest.json
  tar -cf image.tar manifest.json blobs
  fake docker 'case "$*" in
    "image load --input "*) exit 0 ;;
    "image inspect "*) echo "${SERVER_ID:-$IMAGE_ID}" ;;
    "exec k3d-oss-platform-server-0 crictl inspecti $TARGET") jq -nc --arg id "${NODE_ID:-$IMAGE_ID}" "{status:{id:\$id}}" ;;
    *) exit 1 ;;
  esac'
  fake k3d
  fake curl '[[ ! -f http-failure ]] || { rm http-failure; exit 1; }'
  fake kubectl "$(cat <<'KUBECTL'
# Try to consume stdin on each preflight call. Only the dedicated receiver should see the archive.
cat >/dev/null
case "$*" in
  "config current-context") echo "${FAKE_KUBE_CONTEXT:-k3d-oss-platform}" ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "-n openchoreo-control-plane get deployment backstage -o json")
    read -r gen image <current
    jq -nc --arg image "$image" --argjson gen "$gen" '
      {metadata:{uid:"uid",generation:$gen,resourceVersion:($gen|tostring)},
       spec:{template:{spec:{containers:[{name:"backstage",image:$image,imagePullPolicy:"IfNotPresent"}]}}}}'
    ;;
  "-n openchoreo-control-plane patch deployment backstage --type=json -p "*)
    [[ -z ${CONFLICT:-} ]] || exit 1
    read -r gen image <current
    new="$(jq -er --arg img "$image" --arg v "$gen" '
      select([.[] | select(.op == "test") | .value] == ["uid", $v, "backstage", $img]) |
      select([.[] | select(.op != "test") | [.op,.path]] == [["replace","/spec/template/spec/containers/0/image"]]) |
      .[-1].value' <<<"${*: -1}")" || exit 1
    echo "$((gen+1)) $new" >current
    ;;
  "-n openchoreo-control-plane rollout status deployment/backstage "*)
    if [[ -f rollout-failure ]]; then
      rm rollout-failure
      if [[ -n ${CONCURRENT:-} ]]; then echo "4 $TARGET" >current; fi
      exit 1
    fi ;;
  *) exit 1 ;;
esac
KUBECTL
)"
  echo "1 $STOCK" >current
}

preview() {
  run scripts/portal/switch-portal.sh "$tag" "$IMAGE_ID" <image.tar
}

@test "a containerd index and CRI config must describe the same Linux image" {
  export NODE_ID="$IMAGE_ID"
  jq -nc --arg id "$NODE_ID" '{config:{digest:$id}}' >manifest
  manifest="$(sha256sum manifest | cut -d' ' -f1)"
  cp manifest "blobs/sha256/$manifest"
  jq -nc --arg id "sha256:$manifest" '
    {manifests:[{platform:{os:"linux"},digest:$id},{platform:{os:"unknown"}}]}' >index
  IMAGE_ID="sha256:$(sha256sum index | cut -d' ' -f1)"
  cp index "blobs/sha256/${IMAGE_ID#sha256:}"
  jq -nc --arg id "$IMAGE_ID" --arg ref "$TARGET" '
    {manifests:[{digest:$id,annotations:{"io.containerd.image.name":$ref}}]}' >index.json
  tar -cf image.tar manifest.json index.json blobs
  preview
  [ "$status" -eq 0 ]
  echo tampered >"blobs/sha256/$manifest"
  tar -cf image.tar manifest.json index.json blobs
  preview
  [ "$status" -ne 0 ]
  [ "$(grep -c 'docker image load' "$CALLS")" -eq 1 ]
}

@test "a portal preview verifies the relay and node, replaces only the image and checks readiness" {
  preview
  [ "$status" -eq 0 ]
  [ "$(cat current)" = "2 $TARGET" ]
  [[ "$(calls)" == *"k3d image import $TARGET -c oss-platform"* ]]
  [[ "$(calls)" == *'curl '* ]]
  [ "$(grep -c 'patch deployment' "$CALLS")" -eq 1 ]
}

@test "stock restoration needs no image relay and is idempotent" {
  echo "2 $TARGET" >current
  run scripts/portal/switch-portal.sh stock
  [ "$status" -eq 0 ]
  [ "$(cat current)" = "3 $STOCK" ]
  run scripts/portal/switch-portal.sh stock
  [ "$status" -eq 0 ]
  [ "$(grep -c 'patch deployment' "$CALLS")" -eq 1 ]
  [[ "$(calls)" != *docker* ]]
}

@test "other clusters, deployment images and unverified archives cannot reach Docker" {
  run scripts/portal/switch-portal.sh latest "$IMAGE_ID" <image.tar
  [ "$status" -ne 0 ]
  export FAKE_KUBE_CONTEXT=other
  preview
  [ "$status" -ne 0 ]
  unset FAKE_KUBE_CONTEXT
  echo "1 unexpected" >current
  preview
  [ "$status" -ne 0 ]
  echo "1 $STOCK" >current
  run scripts/portal/switch-portal.sh "$(printf '%064d' 5)" "$IMAGE_ID" <image.tar
  [ "$status" -ne 0 ]
  echo 'changed' >"blobs/sha256/$config"
  tar -cf image.tar manifest.json blobs
  preview
  [ "$status" -ne 0 ]
  [[ "$(calls)" != *docker* && "$(calls)" != *'patch deployment'* ]]
}

@test "server and node IDs must both match the tested image" {
  export SERVER_ID=wrong
  preview
  [ "$status" -ne 0 ]
  [[ "$(calls)" != *'k3d image import'* ]]
  unset SERVER_ID
  export NODE_ID=wrong
  preview
  [ "$status" -ne 0 ]
  [[ "$(calls)" != *'patch deployment'* ]]
}

@test "a failed rollout or HTTP check restores and verifies the previous image" {
  for stage in rollout http; do
    echo "1 $STOCK" >current
    touch "$stage-failure"
    preview
    [ "$status" -ne 0 ]
    [[ "$output" == *"Restored and verified $STOCK"* ]]
    [ "$(cat current)" = "3 $STOCK" ]
  done
}

@test "concurrent changes prevent a switch or automatic restoration" {
  export CONFLICT=1
  preview
  [ "$status" -ne 0 ]
  [ "$(cat current)" = "1 $STOCK" ]
  unset CONFLICT
  export CONCURRENT=1
  touch rollout-failure
  preview
  [ "$status" -ne 0 ]
  [[ "$output" == *'refusing to overwrite'* ]]
  [ "$(cat current)" = "4 $TARGET" ]
}
