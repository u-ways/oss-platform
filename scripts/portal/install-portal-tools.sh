#!/usr/bin/env bash
# Generate a flat npm lock in the ignored tools directory. Every package, including
# transitive dependencies and the native bundler, has a version and SRI in versions.env.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
load_versions NODE_VERSION CHROMIUM_HEADLESS_SHELL_VERSION
[[ $# == 0 || ( $# == 1 && $1 == --check ) ]] || die 'usage: install-portal-tools.sh [--check]'
[[ -x "$ROOT/.tools/bin/node" && $("$ROOT/.tools/bin/node" --version) == "v$NODE_VERSION" ]] ||
  die 'run just install-tools for the pinned Node'
case "$(uname -m)" in
  x86_64 | amd64) arch=x64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die 'unsupported portal architecture' ;;
esac

lock() {
  local key
  while IFS='=' read -r key _; do
    [[ $key =~ ^PORTAL_NPM_[A-Z0-9_]+$ ]] || continue
    [[ ${!key} =~ ^(@[a-z0-9-]+/)?[a-z0-9-]+\ [0-9]+\.[0-9]+\.[0-9]+\ sha512-[A-Za-z0-9+/]{86}==$ ]] ||
      die "invalid package pin: $key"
    printf '%s\n' "${!key}"
  done <"${OSS_PLATFORM_VERSIONS_FILE:-$ROOT/versions.env}" |
    jq -Rn --arg arch "$arch" '
      [inputs | split(" ") | select((.[0] | startswith("@esbuild/") | not) or .[0] == ("@esbuild/linux-" + $arch))
        | {name: .[0], version: .[1], integrity: .[2]}] as $pins |
      if ($pins | length) == 0 or ($pins | map(.name) | unique | length) != ($pins | length)
        then error("missing or duplicate portal package pin") else
      {name:"portal-tests", lockfileVersion:3, requires:true, packages:
        ({"": {name:"portal-tests", dependencies:($pins | map({key:.name,value:.version}) | from_entries)}} +
        ($pins | map({key:("node_modules/"+.name),value:{version,integrity,
          resolved:("https://registry.npmjs.org/"+.name+"/-/"+(.name|split("/")|last)+"-"+.version+".tgz")}}) | from_entries))} end'
}

dir="$ROOT/.tools/portal"
if [[ ${1:-} == --check ]]; then
  lock | cmp -s - "$dir/package-lock.json" || die 'portal dependencies changed, run just install-tools'
  jq -e --arg revision "$CHROMIUM_HEADLESS_SHELL_VERSION" \
    '.browsers[] | select(.name == "chromium-headless-shell") | .revision == $revision' \
    "$dir/node_modules/playwright-core/browsers.json" >/dev/null || die 'Playwright and Chromium revisions differ'
  exit 0
fi
mkdir -p "$dir/home"
cd "$dir"
lock >package-lock.json
jq '.packages[""] + {private:true}' package-lock.json >package.json
env -i PATH="$ROOT/.tools/bin:/usr/bin:/bin" HOME="$dir/home" \
  npm ci --ignore-scripts --no-audit --no-fund --no-update-notifier --registry=https://registry.npmjs.org
