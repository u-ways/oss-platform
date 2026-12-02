#!/usr/bin/env bash
# Print recent Falco alerts, one line each, oldest first (design D8 of add-runtime-security):
# time, priority, rule, <namespace>/<pod> and command line, read from the Falco container's
# JSON output and formatted by falco_alerts.py. The kubelet rotates container logs, so the
# window cannot reach past the current log file (k3s keeps 10 MiB per container).
#
# Usage: scripts/runtime-security/show-alerts.sh [since] [namespace] [scope]
#   since      a kubectl duration: <n>s, <n>m or <n>h (default 10m)
#   namespace  only alerts from this namespace (default: all; "" or - also mean all)
#   scope      pods (default): only alerts with Kubernetes metadata; all: also the k3d node's and
#              the host's
# Output: tab-separated lines on stdout; nothing when no alert matches.
# Exit codes: 0 printed (also nothing); 1 the logs could not be read; 2 bad usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

USAGE="usage: show-alerts.sh [since (e.g. 10m)] [namespace|-] [pods|all]"
(($# <= 3)) || die 2 "$USAGE"
since="${1:-10m}"
namespace="${2:-}"
scope="${3:-pods}"
[[ "$since" =~ ^[1-9][0-9]*[smh]$ ]] || die 2 "since must look like 30s, 15m or 2h, not '$since'; $USAGE"
[[ "$namespace" != - ]] || namespace=""
[[ -z "$namespace" || "$namespace" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] ||
  die 2 "'$namespace' is not a namespace name; $USAGE"
case "$scope" in
  pods | all) ;;
  *) die 2 "scope must be pods or all, not '$scope'; $USAGE" ;;
esac
require_cmd kubectl python3
require_cluster

args=(--scope "$scope" --format tsv)
if [[ -n "$namespace" ]]; then
  args+=(--namespace "$namespace")
fi
kubectl -n "$RS_NS" logs -l "$RS_FALCO_SELECTOR" -c falco --since="$since" --tail=-1 --max-log-requests=10 |
  python3 "$ROOT/scripts/runtime-security/falco_alerts.py" "${args[@]}"
