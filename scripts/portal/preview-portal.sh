#!/usr/bin/env bash
# Relay only the last image built and tested in this checkout.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
! run_here || die 'run just preview-portal on the workstation'
[[ $# == 1 && $1 =~ ^[0-9a-f]{64}$ ]] || die 'usage: just preview-portal <64-hex content tag>'
cd "$ROOT"
receipt=.render/portal/receipt
[[ -f $receipt && ! -L $receipt ]] || die 'run just build-portal --image first'
read -r tag id rest <"$receipt"
[[ $tag == "$1" && $id =~ ^sha256:[0-9a-f]{64}$ && -z "$rest" ]] ||
  die 'tag or ID differs from the latest tested portal build'
image="localhost/oss-platform/portal:$tag"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
local_docker() {
  env -i PATH="$PATH" HOME="$work" DOCKER_CONFIG="$work" DOCKER_HOST=unix:///var/run/docker.sock \
    docker "$@"
}
[[ "$(local_docker image inspect --format '{{.Id}}' "$image")" == "$id" ]] ||
  die 'the tested portal image has been removed or replaced'
# The server recipe takes the platform lock before accepting the image on stdin.
local_docker image save "$image" | just switch-portal "$tag" "$id"
