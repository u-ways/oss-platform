#!/usr/bin/env bash
# Record a production release in git and start its canary (design D8 of
# add-progressive-delivery). A workstation recipe, because the workstation holds the git
# checkout: a record written on the server is overwritten by the next sync.
#
#   1. export the release with `just export-release` (delegated); a release that does not exist
#      fails here, before any file is touched
#   2. write the snapshot releases/<ns>/<component>/<release>.yaml and set spec.releaseName in
#      production.yaml (created with 4 replicas when the component has no record yet)
#   3. apply the record with `just apply-release` (delegated; the sync carries the files), which
#      makes OpenChoreo re-render production and the Rollout start a canary that pauses at 25%
#   4. print the git add and git commit commands, or, when the apply failed, how to undo the files
#
# Usage: scripts/progressive-delivery/release-canary.sh <component> <release> [namespace]
# Exit codes: 0 recorded and applied; 1 refused on the server, the export or the apply failed;
#   2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$ROOT/scripts/lib/delegate.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/releases.sh
source "$ROOT/scripts/progressive-delivery/releases.sh"

(($# >= 2 && $# <= 3)) || die 2 "usage: release-canary.sh <component> <release> [namespace]"
component=$1 release=$2 ns=${3:-$PD_DEFAULT_NAMESPACE}
[[ "$component" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ && "$ns" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ &&
  "$release" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || die 2 "component, release and namespace must be DNS labels"

if run_here; then
  die "release-canary records the release in git, so it runs on the workstation, not where the platform lives (OSS_PLATFORM_SERVER=${OSS_PLATFORM_SERVER:-<empty>})"
fi
if command -v docker >/dev/null 2>&1 && [[ -n "$(docker ps -q --filter label=k3d.cluster=oss-platform 2>/dev/null || true)" ]]; then
  die "an oss-platform cluster runs on this machine; run release-canary on your workstation, where the git checkout is"
fi
require_cmd just yq

dir="$(record_dir "$component" "$ns")"
binding="$dir/production.yaml"
snapshot="$dir/$release.yaml"
exported="$(mktemp)"
trap 'rm -f "$exported"' EXIT
just export-release "$component" "$release" "$ns" >"$exported" ||
  die "cannot export ComponentRelease $ns/$release; no file under releases/ was changed"
[[ "$(yq -r '.kind' "$exported")" == ComponentRelease && "$(yq -r '.metadata.name' "$exported")" == "$release" ]] ||
  die "the export of $ns/$release is not that ComponentRelease; no file under releases/ was changed"
project="$(yq -r '.spec.owner.projectName' "$exported")"

new=()
changed=()
mkdir -p "$dir"
if [[ -f "$snapshot" ]]; then changed+=("$snapshot"); else new+=("$snapshot"); fi
cp "$exported" "$snapshot"
if [[ -f "$binding" ]]; then
  changed+=("$binding")
  RELEASE="$release" yq -i '.spec.releaseName = strenv(RELEASE)' "$binding"
else
  new+=("$binding")
  cat >"$binding" <<RECORD
# The production release line of $ns/$component (design D8 of add-progressive-delivery): written by
# \`just release-canary\`, applied by \`just apply-release $component $ns\` and \`just apply-releases\`.
apiVersion: openchoreo.dev/v1alpha1
kind: ReleaseBinding
metadata:
  name: $component-production
  namespace: $ns
spec:
  owner:
    projectName: $project
    componentName: $component
  environment: production
  releaseName: $release
  componentTypeEnvironmentConfigs:
    replicas: 4
RECORD
fi

rel() {
  local f
  for f in "$@"; do printf ' %s' "${f#"$PD_ROOT"/}"; done
}
if ! just apply-release "$component" "$ns"; then
  log "the record was written but not applied. To undo the files:"
  ((${#changed[@]} == 0)) || log "  git restore --$(rel "${changed[@]}")"
  ((${#new[@]} == 0)) || log "  rm$(rel "${new[@]}")"
  exit 1
fi
printf 'recorded %s/%s at release %s; a changed release starts a canary that pauses at 25%% (just get-rollout %s %s)\n' "$ns" "$component" "$release" "$component" "$ns"
printf 'commit it:\n  git add%s\n  git commit -m "chore(releases): release %s to production as %s"\n' \
  "$(rel "$binding" "$snapshot")" "$component" "$release"
