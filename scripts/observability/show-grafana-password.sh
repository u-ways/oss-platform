#!/usr/bin/env bash
# Print the Grafana admin password from the Secret monitoring/grafana-admin (design D6 of
# add-observability): the value only, with no newline when stdout is a pipe, so it can feed a
# password manager. This is the only recipe that prints it.
#
# Usage: scripts/observability/show-grafana-password.sh
# Exit codes: 0 printed; 1 no cluster, or the Secret or its key is missing.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

(($# == 0)) || die "usage: show-grafana-password.sh"
require_cluster
password="$(secret_value "$OBS_GRAFANA_NS" "$OBS_GRAFANA_SECRET" admin-password)" ||
  die "no Grafana admin password; run \`just install-observability\`"
if [[ -t 1 ]]; then
  printf '%s\n' "$password"
else
  printf '%s' "$password"
fi
