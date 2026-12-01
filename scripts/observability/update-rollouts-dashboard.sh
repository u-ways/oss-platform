#!/usr/bin/env bash
# Re-vendor the Argo Rollouts project's example dashboard (design D7 of add-observability): fetch
# examples/dashboard.json at the release tag, unmodified, into
# platform/observability/dashboards/argo-rollouts.json, and print the line to put in versions.env.
# Run it after bumping ARGO_ROLLOUTS_VERSION, then update NOTICE if the version changed;
# `just check-observability` compares the file with the pin.
#
# Usage: scripts/observability/update-rollouts-dashboard.sh [version]   (default ARGO_ROLLOUTS_VERSION)
# Output: ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256=<sha256> on stdout
# Exit codes: 0 vendored; 1 the download failed or is not a dashboard; 2 the version is not a
#   release tag (N.N.N, an optional leading v).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

(($# <= 1)) || die 2 "usage: update-rollouts-dashboard.sh [version]"
load_versions ARGO_ROLLOUTS_VERSION
version="${1:-$ARGO_ROLLOUTS_VERSION}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die 2 "'$version' is not a release tag (N.N.N); a branch or commit would not be reproducible"
require_cmd curl jq sha256sum
url="https://raw.githubusercontent.com/argoproj/argo-rollouts/v$version/examples/dashboard.json"
target="$OBS_DIR/dashboards/argo-rollouts.json"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp" "$url" || die "cannot download $url"
jq -e '.uid == "9zNpieqik" and (.panels | length > 0)' "$tmp" >/dev/null ||
  die "$url is not the Argo Rollouts dashboard (uid 9zNpieqik)"
mv "$tmp" "$target"
trap - EXIT
log "vendored $url to ${target#"$ROOT"/}; set this in versions.env (and the version in NOTICE):"
printf 'ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256=%s\n' "$(sha256sum "$target" | cut -d' ' -f1)"
