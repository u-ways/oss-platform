#!/usr/bin/env bash
# Bring the platform up on the server (design D14 of add-openchoreo-core): create or start the
# k3d cluster, then install every layer in order. Later layers append their install script
# below, in the order their designs give; this stays the platform's only bring-up recipe.
#
# Usage: scripts/openchoreo/create-platform.sh
# Exit codes: 0 every step succeeded; otherwise the failing step's status (later steps do not
#   run).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

STEPS=(
  scripts/foundation/create-cluster.sh
  scripts/openchoreo/install-openchoreo.sh
  scripts/policies/install-gatekeeper.sh
  scripts/policies/apply-policies.sh
  # add-runtime-security: Falco after the guardrails, and again after install-observability, so
  # its auto forwarding finds the monitoring CRDs on the second run (add-observability D16).
  scripts/runtime-security/install-falco.sh
  scripts/observability/install-observability.sh
  scripts/runtime-security/install-falco.sh
  # add-progressive-delivery: Argo Rollouts and the rollout-service objects, after the
  # observability CRDs (its PodMonitor) and after add-runtime-security's second install-falco.
  scripts/progressive-delivery/install-progressive-delivery.sh
  # add-team-tenancy: the teams last, once every layer their cells and checks rely on is in place.
  scripts/team-tenancy/seed-teams.sh
)

(($# == 0)) || die "usage: create-platform.sh"
for step in "${STEPS[@]}"; do
  log "==> ${step##*/}"
  VERIFY_ROWS='' "$ROOT/$step"
done
log "the platform is up; check it with \`just verify-openchoreo\`"
