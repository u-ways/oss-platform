#!/usr/bin/env bash
# Render Argo Rollouts as `just install-rollouts` applies it (design D6 of
# add-progressive-delivery): fetch and verify the release manifests, copy them and
# platform/progressive-delivery/argo-rollouts/ into a temporary tree, pin both images to their
# versions.env digests, and run the pinned kustomize there. Nothing is written to the repository.
#
# Usage: scripts/progressive-delivery/render.sh
# Environment: OSS_PD_ROOT, OSS_PLATFORM_VERSIONS_FILE, XDG_CACHE_HOME (tests)
# Output: the rendered manifests on stdout.
# Exit codes: 0 rendered; 1 a pin is missing, kustomize is not the pinned version, the fetch or
#   the build failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

(($# == 0)) || die "usage: render.sh"
load_versions ARGO_ROLLOUTS_VERSION ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST KUSTOMIZE_VERSION
require_cmd kustomize
got="$(kustomize version 2>/dev/null || true)"
[[ "$got" == "v$KUSTOMIZE_VERSION" ]] ||
  die "kustomize reports '${got:-nothing}', not the pinned v$KUSTOMIZE_VERSION; run \`just install-tools\`"
cache="$("$ROOT/scripts/progressive-delivery/fetch.sh")"

tree="$(mktemp -d)"
trap 'rm -rf "$tree"' EXIT
cp -R "$PD_DIR/argo-rollouts/." "$tree/"
mkdir -p "$tree/upstream"
cp "$cache/install.yaml" "$cache/dashboard-install.yaml" "$tree/upstream/"
(
  cd "$tree"
  kustomize edit set image \
    "quay.io/argoproj/argo-rollouts=quay.io/argoproj/argo-rollouts:v$ARGO_ROLLOUTS_VERSION@$ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST" \
    "quay.io/argoproj/kubectl-argo-rollouts=quay.io/argoproj/kubectl-argo-rollouts:v$ARGO_ROLLOUTS_VERSION@$ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST"
  kustomize build .
) || die "kustomize build of $PD_DIR/argo-rollouts failed"
