#!/usr/bin/env bash
# Make a fresh workspace from the verified public release, never from a developer's checkout.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
! run_here || die "run just build-portal on the workstation"
load_versions PORTAL_SOURCE_COMMIT PORTAL_SOURCE_SHA256_ANY PORTAL_YARN_VERSION \
  PORTAL_YARN_SHA256_ANY PORTAL_LOCK_SHA256_ANY NODE_VERSION OPENCHOREO_VERSION
require_cmd sha256sum tar jq yq patch
cd "$ROOT"

case ${1:-} in
  --offline | --prepare | '') ;;
  *) die 'usage: just build-portal [--prepare|--offline]' ;;
esac
(( $# <= 1 )) || die 'usage: just build-portal [--prepare|--offline]'
[[ -x .tools/bin/node && $(.tools/bin/node --version) == "v$NODE_VERSION" ]] || die 'run just install-tools'
base="$ROOT/.render/portal"
cache="$ROOT/.tools/portal-source"
mkdir -p "$base" "$cache"
archive="$cache/$PORTAL_SOURCE_COMMIT.tar.gz"
work="$(mktemp -d "$base/stage.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

verify() {
  printf '%s  %s\n' "$1" "$2" | sha256sum --check --status || die "checksum mismatch for ${2##*/}"
}
if [[ ! -f "$archive" ]]; then
  [[ ${1:-} != --offline ]] || die 'cache the public portal source with just build-portal --prepare'
  curl -fsSL --retry 3 "https://api.github.com/repos/openchoreo/backstage-plugins/tarball/$PORTAL_SOURCE_COMMIT" -o "$work/source.tar.gz"
  verify "$PORTAL_SOURCE_SHA256_ANY" "$work/source.tar.gz"
  mv "$work/source.tar.gz" "$archive"
fi
verify "$PORTAL_SOURCE_SHA256_ANY" "$archive"
tar -xzf "$archive" --strip-components=1 -C "$work"
cd "$work"
yarn=".yarn/releases/yarn-$PORTAL_YARN_VERSION.cjs"
verify "$PORTAL_YARN_SHA256_ANY" "$yarn"
verify "$PORTAL_LOCK_SHA256_ANY" yarn.lock
[[ $(<VERSION) == "$OPENCHOREO_VERSION" && $(jq -r .version packages/portal-app/package.json) == "$OPENCHOREO_VERSION" ]] ||
  die 'the portal source and control plane versions differ'
patch --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/portal.patch"

# Use the bundled Yarn with a separate cache. Pass no login, workstation settings or .env to the build.
network=1
if [[ ${1:-} == --offline ]]; then network=0; fi
portal_yarn() {
  env -i PATH="$ROOT/.tools/bin:/usr/bin:/bin" HOME="$cache/home" CI=true \
    YARN_ENABLE_TELEMETRY=0 YARN_ENABLE_NETWORK="$network" YARN_ENABLE_GLOBAL_CACHE=0 \
    YARN_NPM_REGISTRY_SERVER=https://registry.npmjs.org YARN_CACHE_FOLDER="$cache/yarn" \
    NODE_OPTIONS=--max-old-space-size=8192 node "$yarn" "$@"
}
portal_yarn install --immutable --mode=skip-build
verify "$PORTAL_LOCK_SHA256_ANY" yarn.lock
if [[ ${1:-} == --prepare ]]; then exit 0; fi
"$ROOT/scripts/portal/stage-portal.sh" packages/portal-app/src/osp
portal_yarn tsc --noEmit
portal_yarn workspace app build
[[ -s packages/app/dist/index.html ]] || die 'missing frontend bundle'
yq -o=json '{"extensions": .app.extensions, "pages": .app.pages}' app-config.production.yaml >"$base/navigation.json"
rm -rf "$base/dist"
mv packages/app/dist "$base/dist"
cd "$ROOT"
scripts/portal/check-portal.sh --built
log 'Built .render/portal/dist'
