#!/usr/bin/env bash
# Promote a component's paused production canary to its next step, or with --full past every
# remaining step (design D8 of add-progressive-delivery). It finds the component's single
# production Rollout by OpenChoreo's labels and runs the pinned kubectl-argo-rollouts plugin on it
# with the platform's kubeconfig and context. Promote changes only the Rollout's status and
# spec.paused, which OpenChoreo never renders, so OpenChoreo's re-apply never undoes it.
#
# Usage: scripts/progressive-delivery/promote-rollout.sh <component> [namespace] [--full]
# Exit codes: the plugin's; 1 when no Rollout, or more than one, carries the labels (listed); 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

usage="usage: promote-rollout.sh <component> [namespace] [--full]"
flags=()
args=()
for a in "$@"; do
  case "$a" in
    --full) flags=(--full) ;;
    -*) die 2 "$usage" ;;
    *) args+=("$a") ;;
  esac
done
((${#args[@]} >= 1 && ${#args[@]} <= 2)) || die 2 "$usage"
require_cmd kubectl kubectl-argo-rollouts
require_cluster
find_rollout "${args[@]}" || exit 1
exec kubectl-argo-rollouts --context "$KUBE_CONTEXT" -n "$ROLLOUT_NS" promote "$ROLLOUT_NAME" ${flags[@]+"${flags[@]}"}
