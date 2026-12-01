#!/usr/bin/env bash
# Abort a component's production canary, so every pod goes back to the stable release (design
# D8 of add-progressive-delivery). Recording the stable release again is the durable rollback.
# It finds the component's single production Rollout by OpenChoreo's labels and runs the pinned
# kubectl-argo-rollouts plugin on it with the platform's kubeconfig and context. Promote and abort
# change only the Rollout's status (and spec.paused, which OpenChoreo never renders), so
# OpenChoreo's re-apply never undoes them.
#
# Usage: scripts/progressive-delivery/abort-rollout.sh <component> [namespace]
# Exit codes: the plugin's; 1 when no Rollout, or more than one, carries the labels (listed); 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

(($# >= 1 && $# <= 2)) || die 2 "usage: abort-rollout.sh <component> [namespace]"
require_cmd kubectl kubectl-argo-rollouts
require_cluster
find_rollout "$@" || exit 1
exec kubectl-argo-rollouts --context "$KUBE_CONTEXT" -n "$ROLLOUT_NS" abort "$ROLLOUT_NAME"
