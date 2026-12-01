#!/usr/bin/env bash
# Render every Helm release of the OpenChoreo core with the pinned charts and our values (design
# "Render checks" of add-openchoreo-core), for check-render.sh. The plane charts validate our
# values against their strict schemas here. OpenBao gets a placeholder root token, and ThunderID
# reads its console password through passwordRef, so no output holds a generated value.
#
# Usage: scripts/openchoreo/render.sh [output directory]   (default .render/openchoreo)
# Output: <release>.yaml per release in the directory (replaced on every run). Chart archives
#   are verified against versions.env and cached in ~/.cache/oss-platform/charts; the network
#   is needed only on a cold cache.
# Exit codes: 0 rendered; 1 a checksum mismatch, a pull or a render failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

out="${1:-$ROOT/.render/openchoreo}"
load_versions K3S_IMAGE OPENCHOREO_VERSION
require_cmd helm sha256sum
kube_version="${K3S_IMAGE#*:v}"
kube_version="${kube_version%%-*}"
[[ "$kube_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "cannot read the Kubernetes version from K3S_IMAGE=$K3S_IMAGE"

rm -rf "$out"
mkdir -p "$out"
while read -r release _; do
  archive="$(fetch_chart "$release")"
  oc_release "$release"
  args=(template "$release" "$archive" --namespace "$REL_NAMESPACE" --kube-version "$kube_version")
  if [[ "$REL_VALUES" != - ]]; then args+=(--values "$OC_DIR/$REL_VALUES"); fi
  if [[ "$release" == openbao ]]; then args+=(--values "$OC_DIR/render/values-openbao-render.yaml"); fi
  helm "${args[@]}" >"$out/$release.yaml" 2>"$out/$release.err" ||
    die "helm template of $release failed: $(grep -m1 . "$out/$release.err" || echo 'no output')"
  rm -f "$out/$release.err"
done < <(oc_releases)
log "rendered $(find "$out" -name '*.yaml' | wc -l) releases into ${out#"$ROOT"/}"
