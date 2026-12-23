#!/usr/bin/env bash
# Stage only the feature code. Resolve optional imports at build time, never via a run-time URL.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ $# == 1 && ! -e $1 ]] || die 'expected a new portal staging directory'
dest="$1"
mkdir -p "$dest"
cp -R "$ROOT/platform/portal/." "$dest/"

services=undefined operations=undefined
{
  echo "import { register } from './registry'"
  if [[ -f "$dest/services/index.tsx" ]]; then
    echo "import { ServiceView } from './services'"
    services=ServiceView
  fi
  if [[ -f "$dest/operations/index.tsx" ]]; then
    echo "import { OperationsView } from './operations'"
    operations=OperationsView
  fi
  echo "export const registry = register($services, $operations)"
} >"$dest/available.ts"

apps="$(awk -F '\t' '$1 == "apps" && $5 != "-" && $8 ~ (":" $5 "$") { print $8 }' "$ROOT/platform/foundation/ports.tsv")"
[[ "$apps" =~ ^(http)://\*(\.[a-z0-9.-]+):([1-9][0-9]{0,4})$ ]] || die 'invalid apps tunnel in the port registry'
printf "export const appsGateway = { scheme: '%s', suffix: '%s', port: %s } as const\n" \
  "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" >"$dest/gateway.ts"

# Reuse the Support link. Never take a pairing code, credentials or a destination
# from a query string or the workstation environment.
companion="$(yq -r '.backstage.appConfig.app.support.items[].links[] | select(.title == "Teams") | .url' \
  "$ROOT/platform/openchoreo/control-plane/values-control-plane.yaml")"
[[ "$companion" == 'http://127.0.0.1:8765/' ]] || die 'invalid Teams companion link'
printf "export const teamsCompanion = '%s'\n" "$companion" >>"$dest/gateway.ts"

# Keep the document out of the bundle. Only render the reviewed bytes read
# from the catalogue under the signed-in account.
digest="$(sha256sum "$ROOT/examples/payments-receipts/asyncapi.yaml" | cut -d' ' -f1)"
printf "export const receiptDigest = '%s'\n" "$digest" >"$dest/receiptDigest.ts"
