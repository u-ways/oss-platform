#!/usr/bin/env bash
# Called only after building and exercising both bundles. Keep the backend, templates
# and operator configuration of the exact stock image, replacing just app/dist.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
! run_here || die 'package the portal on the workstation'
load_versions OPENCHOREO_VERSION PORTAL_STOCK_IMAGE_DIGEST
[[ $OPENCHOREO_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $PORTAL_STOCK_IMAGE_DIGEST =~ ^sha256:[0-9a-f]{64}$ ]] ||
  die 'invalid stock portal pin'
[[ $# == 2 && -d $1 && ! -L $1 && -s $2 ]] || die 'run just build-portal --image'
require_cmd docker sha256sum
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/home" "$work/context"
cp -R "$1" "$work/context/dist"
config="$(sha256sum "$2" | cut -d' ' -f1)"
cd "$work/context"
[[ -s dist/index.html.tmpl && -s dist/.config-schema.json && -d dist/static && ! -e dist/public &&
  -z $(find dist ! -type d \( ! -type f -o -name '*.map' -o -name '.env*' -o -name '*.test.*' \) -print -quit) ]] ||
  die 'unexpected portal image payload'
template="$(sha256sum dist/index.html.tmpl | cut -d' ' -f1)"
cat >Dockerfile <<EOF
FROM ghcr.io/openchoreo/openchoreo-ui:v$OPENCHOREO_VERSION@$PORTAL_STOCK_IMAGE_DIGEST
WORKDIR /app
RUN ["/nodejs/bin/node", "-e", "const fs=require('node:fs'), path=require('node:path'), assert=require('node:assert/strict'), dir=path.resolve(require.resolve('app/package.json'),'../dist'); assert.equal(dir,'/app/packages/app/dist'); assert.equal(require('app/package.json').version,'$OPENCHOREO_VERSION'); assert.equal(require('node:crypto').createHash('sha256').update(fs.readFileSync('app-config.yaml')).digest('hex'),'$config'); fs.accessSync(dir+'/index.html.tmpl'); fs.rmSync(dir,{recursive:true})"]
COPY --chown=1000:1000 dist/ /app/packages/app/dist/
RUN ["/nodejs/bin/node", "-e", "const fs=require('node:fs'), dir='packages/app/dist/'; fs.accessSync(dir+'static'); JSON.parse(fs.readFileSync(dir+'.config-schema.json')); require('node:assert/strict').equal(require('node:crypto').createHash('sha256').update(fs.readFileSync(dir+'index.html.tmpl')).digest('hex'),'$template')"]
EOF
tag="$(find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)"
image="localhost/oss-platform/portal:$tag"
# A clean client config prevents login forwarding and ignores remote Docker contexts.
local_docker() {
  env -i PATH="$PATH" HOME="$work/home" DOCKER_CONFIG="$work/home" DOCKER_HOST=unix:///var/run/docker.sock \
    docker "$@"
}
local_docker build --network=none --tag "$image" .
id="$(local_docker image inspect --format '{{.Id}}' "$image")"
[[ $id =~ ^sha256:[0-9a-f]{64}$ ]] || die 'invalid local portal image ID'
mkdir -p "$ROOT/.render/portal"
receipt="$(mktemp "$ROOT/.render/portal/receipt.XXXXXXXX")"
printf '%s %s\n' "$tag" "$id" >"$receipt"
mv "$receipt" "$ROOT/.render/portal/receipt"
log "Built local image $image"
log "To preview on the lab cluster, run just preview-portal $tag"
