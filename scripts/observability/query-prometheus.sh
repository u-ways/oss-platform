#!/usr/bin/env bash
# Run one instant PromQL query (design D10 of add-observability) and print one line per series:
# "<labels as JSON><TAB><value>". Through Grafana by default; set PROMQL_VIA=apiserver on the
# server to go straight to Prometheus through the API server.
#
# Usage: scripts/observability/query-prometheus.sh EXPR
# Exit codes: 0 answered; 1 Prometheus reported an error (printed) or the transport failed;
#   2 bad usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# == 1)) && [[ -n "$1" ]] || {
  printf 'usage: query-prometheus.sh EXPR (quote the expression)\n' >&2
  exit 2
}
require_cluster
exec "$ROOT/scripts/observability/promql.sh" query "$1"
