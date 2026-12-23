#!/usr/bin/env bash
# A binary ConfigMap can mount this unmodified pure Python zip in each client.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ $# == 0 || ( $# == 1 && $1 == --check ) ]] || die 'expected --check or no arguments'
load_versions NATS_PY_VERSION NATS_PY_WHEEL_URL NATS_PY_SHA256_ANY
[[ $NATS_PY_WHEEL_URL == https://files.pythonhosted.org/packages/*/nats_py-"$NATS_PY_VERSION"-py3-none-any.whl ]] ||
  die 'unexpected nats-py wheel'
wheel="$ROOT/.tools/queue/nats.whl"
verify() {
  printf '%s  %s\n' "$NATS_PY_SHA256_ANY" "$1" | sha256sum --check --status
}
if [[ -f "$wheel" ]] && verify "$wheel"; then exit 0; fi
[[ $# == 0 ]] || die 'missing or changed nats-py wheel, run just install-tools'
mkdir -p "${wheel%/*}"
work="$(mktemp "$wheel.XXXXXXXX")"
trap 'rm -f "$work"' EXIT
curl -qfsS --retry 3 "$NATS_PY_WHEEL_URL" -o "$work"
verify "$work" || die 'checksum mismatch for nats-py'
mv "$work" "$wheel"
