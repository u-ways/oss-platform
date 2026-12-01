#!/usr/bin/env bash
# Run kubectl against the platform cluster (design D5). A [server] recipe: from the workstation
# it runs on the server through delegation, so the workstation never holds a kubeconfig.
#
# Usage: scripts/foundation/run-kubectl.sh <kubectl argument>…
# Exit codes: kubectl's; 1 when the oss-platform cluster is missing or unhealthy.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

require_cluster
exec kubectl "$@"
