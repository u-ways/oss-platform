#!/usr/bin/env bash
# Switch only the existing Backstage Deployment during an explicit lab rehearsal.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

load_versions OPENCHOREO_VERSION
ns=openchoreo-control-plane
stock="ghcr.io/openchoreo/openchoreo-ui:v$OPENCHOREO_VERSION"
if [[ $# == 1 && $1 == stock ]]; then
  target="$stock"
elif [[ $# == 2 && $1 =~ ^[0-9a-f]{64}$ && $2 =~ ^sha256:[0-9a-f]{64}$ && ! -t 0 ]]; then
  target="localhost/oss-platform/portal:$1"
  id="$2"
else
  die 'use just preview-portal <64-hex content tag> or just switch-portal stock'
fi

# Preserve the relay until cluster and deployment identity checks have finished.
exec 7<&0 </dev/null
require_cluster
oc_install_lock
work="$(mktemp -d "$OSS_STATE_DIR/portal.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

# Retain only the concurrency guards and image, never the pod environment.
deployment() {
  kubectl -n "$ns" get deployment backstage -o json | jq -er '
    .spec.template.spec.containers as $containers |
    select(($containers | length) == 1 and $containers[0].name == "backstage" and
      $containers[0].imagePullPolicy == "IfNotPresent" and .metadata.uid and
      .metadata.generation and .metadata.resourceVersion) |
    [.metadata.uid, .metadata.generation, .metadata.resourceVersion, $containers[0].image] | @tsv'
}

before="$(deployment)" || die 'expected the stock Backstage deployment with IfNotPresent'
read -r uid generation version previous <<<"$before"
[[ $previous == "$stock" || $previous =~ ^localhost/oss-platform/portal:[0-9a-f]{64}$ ]] ||
  die 'unrecognised Backstage image, refusing to overwrite it'

# Docker with the containerd image store identifies the OCI index. CRI reports
# the runnable image's config digest. Check the chain before loading the archive.
blob() {
  local digest=$1 file
  [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  file="$work/${digest#sha256:}"
  tar -xOf "$archive" "blobs/sha256/${digest#sha256:}" >"$file" || return 1
  [[ "$(sha256sum "$file" | cut -d' ' -f1)" == "${digest#sha256:}" ]] || return 1
  cat "$file"
}

if [[ $target != "$stock" ]]; then
  archive="$work/portal.tar"
  cat <&7 >"$archive"
  # Inspect the archive before loading it. Only this tag may enter the server store.
  config="$(tar -xOf "$archive" manifest.json | jq -er --arg ref "$target" '
    select([.[].RepoTags[]?] == [$ref]) | .[] | select(.RepoTags == [$ref]) | .Config')" ||
    die 'the transferred archive must contain exactly the requested portal image'
  [[ $config =~ ^(blobs/sha256/[0-9a-f]{64}|[0-9a-f]{64}\.json)$ ]] ||
    die 'invalid portal config path'
  actual="$(tar -xOf "$archive" "$config" | sha256sum | cut -d" " -f1)"
  [[ $config == "blobs/sha256/$actual" || $config == "$actual.json" ]] ||
    die 'the transferred portal config failed verification'
  if [[ sha256:$actual != "$id" ]]; then
    tar -xOf "$archive" index.json | jq -e --arg ref "$target" --arg id "$id" '
      .manifests | length == 1 and .[0].digest == $id and
        .[0].annotations["io.containerd.image.name"] == $ref' >/dev/null ||
      die 'the transferred portal index does not match the build receipt'
    manifest="$(blob "$id" | jq -er --arg id "$id" '
      if .config then $id else
        [.manifests[] | select(.platform.os == "linux")] | select(length == 1) | .[0].digest end')" ||
      die 'expected one Linux image in the tested portal build'
    [[ "$(blob "$manifest" | jq -er '.config.digest')" == "sha256:$actual" ]] ||
      die 'the transferred portal manifest does not match the tested config'
  fi
  docker image load --input "$archive" >/dev/null || die 'could not load the portal image'
  [[ "$(docker image inspect --format '{{.Id}}' "$target")" == "$id" ]] ||
    die 'the server Docker image differs from the tested build'
  k3d image import "$target" -c "$CLUSTER_NAME" || die 'could not import the portal image into k3d'
  node_id="$(docker exec "$SERVER_NODE" crictl inspecti "$target" | jq -er .status.id)" ||
    die 'could not inspect the portal image in the platform node'
  [[ $node_id == "sha256:$actual" ]] || die 'the platform node image differs from the tested build'
fi
exec 7<&-

replace_image() {
  local patch
  patch="$(jq -nc --arg uid "$uid" --arg version "$1" --arg from "$2" --arg to "$3" '
    "/spec/template/spec/containers/0" as $container |
    [{op:"test", path:"/metadata/uid", value:$uid},
     {op:"test", path:"/metadata/resourceVersion", value:$version},
     {op:"test", path:($container+"/name"), value:"backstage"},
     {op:"test", path:($container+"/image"), value:$from},
     {op:"replace", path:($container+"/image"), value:$to}]')" || return 1
  kubectl -n "$ns" patch deployment backstage --type=json -p "$patch" >/dev/null
}

# Status updates advance resourceVersion. A change to the spec advances generation.
owned() {
  local state current_uid current_generation current_image
  state="$(deployment)" || return 1
  read -r current_uid current_generation version current_image <<<"$state"
  [[ $current_uid == "$uid" && $current_generation == "$generation" && $current_image == "$1" ]]
}

ready() {
  kubectl -n "$ns" rollout status deployment/backstage --timeout="${KUBE_WAIT_TIMEOUT}s" &&
    (wait_for_http http://openchoreo.localhost:8180/) && owned "$1"
}

restore() {
  if ! owned "$target"; then
    warn 'deployment changed or could not be verified, refusing to overwrite it during recovery'
  elif replace_image "$version" "$target" "$previous"; then
    generation=$((generation + 1))
    if ready "$previous"; then
      log "Restored and verified $previous"
    else
      warn 'previous image restored but readiness could not be confirmed'
    fi
  else
    warn 'guarded restoration failed, inspect the Backstage deployment'
  fi
}

if [[ $target != "$previous" ]]; then
  replace_image "$version" "$previous" "$target" ||
    die 'could not change the portal image, check for concurrent deployment changes'
  generation=$((generation + 1))
  trap 'restore; rm -rf "$work"' EXIT
fi
ready "$target" || die 'portal rollout, HTTP readiness or deployment identity check failed'
trap 'rm -rf "$work"' EXIT
log "Portal ready with $target"
