#!/usr/bin/env bash
# Run one set of the PromQL checks (design D10 of add-observability) through Grafana, or through
# the API server with PROMQL_VIA=apiserver set on the server. Parameters are name=value
# arguments, because delegation to the server passes arguments but no workstation environment.
#
# Usage: scripts/observability/verify-promql.sh SET [name=value …]
# Exit codes: those of promql.sh check: 0 every check passed; 1 a check failed; 2 an unknown set
#   or a missing or unsafe parameter.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# >= 1)) || {
  printf 'usage: verify-promql.sh SET [name=value …]; the sets are:\n' >&2
  "$ROOT/scripts/observability/promql.sh" list >&2
  exit 2
}
# An unknown set or a bad parameter exits 2 before any cluster call
if [[ "$1" != -* ]]; then
  PROMQL_FILE="${PROMQL_FILE:-$ROOT/platform/observability/promql-checks.yaml}"
  if [[ -f "$PROMQL_FILE" && "$(SET="$1" yq '.sets | has(strenv(SET))' "$PROMQL_FILE")" != true ]]; then
    exec "$ROOT/scripts/observability/promql.sh" check "$@"
  fi
fi
require_cluster
exec "$ROOT/scripts/observability/promql.sh" check "$@"
