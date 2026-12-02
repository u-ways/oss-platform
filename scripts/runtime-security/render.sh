#!/usr/bin/env bash
# Render the Falco release exactly as `just install-falco` installs it (design D13 of
# add-runtime-security): the verified chart archive, values.yaml and the pinned arguments from
# versions.env. Every render passes --skip-tests, so the chart's untagged Helm test hook never
# appears. Used by the offline checks and for review; it talks to no cluster.
#
# Usage: scripts/runtime-security/render.sh [--forwarding] [--rules <file>]
#   --forwarding    add values-forwarding.yaml and the monitoring.coreos.com/v1 capability that
#                   the Falcosidekick ServiceMonitor is gated on (a cluster with the observability
#                   stack)
#   --overlay-only  add values-forwarding.yaml without the capability (tests the gate)
#   --rules <file>  load this rules file instead of the platform's (tests the roll-out checksum)
# Output: the rendered manifests on stdout.
# Exit codes: 0 rendered; 1 the chart could not be fetched or verified, or helm failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

usage="usage: render.sh [--forwarding | --overlay-only] [--rules <file>]"
overlay="" capability="" rules="$RS_RULES_FILE"
while (($#)); do
  case "$1" in
    --forwarding) overlay=1 capability=1 ;;
    --overlay-only) overlay=1 capability="" ;;
    --rules)
      (($# >= 2)) || die "$usage"
      rules=$2
      shift
      ;;
    *) die "$usage" ;;
  esac
  shift
done

load_versions "${RS_KEYS[@]}"
require_cmd helm sha256sum
archive="$(rs_chart_archive)"
rs_helm_args "$rules"
args=(template "$RS_RELEASE" "$archive" --namespace "$RS_NS" --skip-tests --values "$RS_VALUES")
if [[ -n "$overlay" ]]; then
  args+=(--values "$RS_FORWARDING_VALUES")
fi
if [[ -n "$capability" ]]; then
  args+=(--api-versions monitoring.coreos.com/v1)
fi
helm "${args[@]}" "${RS_HELM_ARGS[@]}"
