#!/usr/bin/env bash
# Make a fresh workspace from the verified public release, never from a developer's checkout.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
! run_here || die "run just build-portal on the workstation"
load_versions PORTAL_SOURCE_COMMIT PORTAL_SOURCE_SHA256_ANY PORTAL_YARN_VERSION \
  PORTAL_YARN_SHA256_ANY PORTAL_LOCK_SHA256_ANY NODE_VERSION OPENCHOREO_VERSION NATS_IMAGE TEAMS_CONTROLLER_IMAGE
require_cmd sha256sum tar jq yq patch python3
cd "$ROOT"

usage='usage: just build-portal [--prepare|--offline|--catalogue|--image]'
(( $# <= 1 )) || die "$usage"
case ${1:-} in
  --offline | --catalogue | --prepare | '') ;;
  --image) require_cmd docker ;;
  *) die "$usage" ;;
esac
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
  curl -qfsSL --retry 3 "https://api.github.com/repos/openchoreo/backstage-plugins/tarball/$PORTAL_SOURCE_COMMIT" -o "$work/source.tar.gz"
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
patch --dry-run --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/portal.patch"
patch --dry-run --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/http-try-out.patch"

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
# The backend only accepts the validated, local Payments contract. Exercise the
# real provider, Backstage processors and permission policy on unprivileged fixtures.
catalog=plugins/catalog-backend-module-openchoreo/src
patch --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/catalogue.patch"
cp "$ROOT/platform/queue/"{catalogue,receiptTryOut}.ts "$catalog/"
app="$ROOT/examples/payments-receipts"
python3 "$app/contract.py"
{ printf 'export const definition = '; jq -Rs . "$app/asyncapi.yaml"; } >"$catalog/receiptDefinition.ts"
mkdir overlay
PYTHONPATH="$ROOT/scripts/queue" python3 - <<'REGISTRATIONS' >overlay/registrations.json
import json
from manifests import Cells, registrations

print(json.dumps(registrations(Cells("platform-dev", "payments-dev"))))
REGISTRATIONS
# Match the release's CommonJS entry points, leaving every package dependency
# with the pinned image. Only the two compiled files enter the build context.
portal_node() {
  env -i PATH="$ROOT/.tools/bin:/usr/bin:/bin" HOME="$cache/home" node -
}
portal_node <<'MODULES'
for (const plugin of ['catalog-backend-module-openchoreo', 'permission-backend-module-openchoreo-policy']) {
  require('esbuild').buildSync({ entryPoints: [`plugins/${plugin}/src/index.ts`], outfile: `overlay/${plugin}.cjs`,
    bundle: true, packages: 'external', platform: 'node', format: 'cjs', target: 'node22' })
}
MODULES
cat "$ROOT/tests/portal/"{openchoreo,receiptTryOut,catalogue}.cjs | portal_node
mv receipts.json "$base/"
if [[ ${1:-} == --catalogue ]]; then exit 0; fi
config='app-config.production.yaml'
verify_config="$(sha256sum "$config")"
yq -o=json '.catalog.locations' "$config" | jq -e '
  length == 15 and
  all(.[]; .type == "file") and
  ([.[] | select(.target == "/app/catalog-entities/org.yaml" and .rules == [{"allow":["Group"]}])] | length == 1) and
  ([.[] | select((.target | test("^/app/templates/[a-z0-9-]+/template.yaml$")) and
    .rules == [{"allow":["Template"]}]) | .target] | unique | length == 14)
' >/dev/null || die 'unexpected organisation or template locations'
while IFS= read -r location; do
  [[ -s "${location#/app/}" ]] || die 'stock catalogue file is missing'
done < <(yq -r '.catalog.locations[].target' "$config")

bundle() {
  local dest="packages/app/dist" target="$1" file
  portal_yarn workspace app build
  for file in index.html index.html.tmpl .config-schema.json; do
    [[ -s "$dest/$file" ]] || die "missing $target frontend file: $file"
  done
  [[ -d "$dest/static" && ! -e "$dest/public" && -z $(find "$dest" -type l -print -quit) ]] ||
    die "unexpected $target frontend layout"
  find "$dest" -type f -name '*.map' -delete
  mv "$dest" "$target"
}

# Build stock before applying the integration, using the same immutable install.
bundle stock
patch --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/portal.patch"
patch --batch --fuzz=0 -p1 <"$ROOT/scripts/portal/http-try-out.patch"
cp "$ROOT/platform/portal/httpTarget.ts" plugins/openchoreo/src/components/ApiTryOut/
"$ROOT/scripts/portal/stage-portal.sh" packages/portal-app/src/osp
portal_yarn tsc --noEmit
bundle dist
sha256sum -c --status <<<"$verify_config" || die 'production configuration changed'
# Test the pinned backend's actual schema filtering and template renderer with
# synthetic sign-in. Only the unconfigured enhanced dist/ can enter the image.
yq -o=json '{"extensions": .app.extensions, "pages": .app.pages}' "$config" >navigation.json
yq -o=json '.backstage.appConfig.app.support' "$ROOT/platform/openchoreo/control-plane/values-control-plane.yaml" >support.json
env -i PATH="$ROOT/.tools/bin:/usr/bin:/bin" HOME="$cache/home" node - <"$ROOT/tests/portal/render.cjs"
yq -o=json '{"kind": .kind, "apiVersion": .apiVersion, "metadata": .metadata,
  "spec": {"parameters": .spec.parameters, "owner": .spec.owner, "type": .spec.type,
    "formDecorators": .spec.EXPERIMENTAL_formDecorators}}' templates/create-openchoreo-namespace/template.yaml >"$base/namespace.json"
rm -rf "$base/dist" "$base/stock"
mv dist stock "$base/"
mv dist.html stock.html "$base/"
cd "$ROOT"
scripts/portal/check-portal.sh --browser --built
log 'Built .render/portal/dist and .render/portal/stock'
if [[ ${1:-} == --image ]]; then scripts/portal/package-portal.sh "$base/dist" "$work/$config" "$work/overlay"; fi
