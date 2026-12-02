#!/usr/bin/env bash
# Install or converge Argo Rollouts at ARGO_ROLLOUTS_VERSION (design D6 and D7 of
# add-progressive-delivery): verify the release manifests, render them with the pinned kustomize
# (hardened controller and dashboard, read-only dashboard role, dashboard ingress policy,
# NodePort 30031), apply the result with server-side apply (the rollouts and analysisruns CRDs are
# too large for client-side apply's annotation), and wait for the five CRDs and both Deployments.
# Running it again changes nothing and restarts no pod.
#
# Usage: scripts/progressive-delivery/install-rollouts.sh
# Exit codes: 0 installed and available; 1 a step failed (the message names it). A checksum
#   mismatch fails before any cluster call.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

CRDS=(rollouts analysisruns analysistemplates clusteranalysistemplates experiments)
(($# == 0)) || die "usage: install-rollouts.sh"
load_versions ARGO_ROLLOUTS_VERSION
require_cmd kubectl

rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
"$ROOT/scripts/progressive-delivery/render.sh" >"$rendered" || die "cannot render Argo Rollouts; nothing was applied"
require_cluster

log "applying Argo Rollouts v$ARGO_ROLLOUTS_VERSION (server-side, field manager $FIELD_MANAGER)"
kubectl apply --server-side --field-manager="$FIELD_MANAGER" -f "$rendered" >/dev/null ||
  die "kubectl apply --server-side of Argo Rollouts failed"
targets=()
for crd in "${CRDS[@]}"; do targets+=("crd/$crd.argoproj.io"); done
kubectl wait --for=condition=Established --timeout="${KUBE_WAIT_TIMEOUT}s" "${targets[@]}" >/dev/null ||
  die "the argoproj.io CRDs were not Established within ${KUBE_WAIT_TIMEOUT}s: ${targets[*]}"
wait_for_deployments "$ROLLOUTS_NS" argo-rollouts argo-rollouts-dashboard
log "Argo Rollouts v$ARGO_ROLLOUTS_VERSION is available in $ROLLOUTS_NS"
