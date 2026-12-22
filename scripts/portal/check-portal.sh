#!/usr/bin/env bash
# Type-check and run only local tests. The browser suite uses a fresh profile with no network.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
cd "$ROOT"
suite='test'
if [[ ${1:-} == --browser ]]; then
  suite=browser
  shift
  if [[ ${1:-} == --built ]]; then
    suite=built
    shift
  fi
fi
[[ $# == 0 ]] || die 'usage: just test-portal-browser [--built]'
scripts/portal/install-portal-tools.sh --check
tools="$ROOT/.tools/portal"
[[ -f "$tools/node_modules/typescript/bin/tsc" ]] ||
  die 'portal tools missing or out of date, run just install-tools'
stage="$(mktemp -d "$tools/check.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
scripts/portal/stage-portal.sh "$stage/platform/portal"
mkdir -p "$stage/tests"
cp -R tests/portal "$stage/tests/"
cp scripts/portal/tsconfig.json "$stage/"
.tools/bin/node "$tools/node_modules/typescript/bin/tsc" --project "$stage"
mapfile -d '' -t files < <(find "$stage/out/tests/portal" -name "*.$suite.js" -type f -print0 | sort -z)
((${#files[@]} > 0)) || die "no portal $suite files found"
.tools/bin/node --test --test-reporter=spec "${files[@]}"
