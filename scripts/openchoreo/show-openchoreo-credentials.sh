#!/usr/bin/env bash
# Print the console and ThunderID console logins from Secret
# oss-platform-system/openchoreo-credentials (design D6 of add-openchoreo-core).
#
# Usage: scripts/openchoreo/show-openchoreo-credentials.sh [--all]   (--all: every console user)
# Output: URLs, users and passwords on stdout. This and show-mcp-token are the only recipes
#   that print a credential.
# Exit codes: 0 printed; 1 the cluster or the Secret is missing, or a usage error.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

[[ $# -eq 0 || ($# -eq 1 && "$1" == --all) ]] || die "usage: show-openchoreo-credentials.sh [--all]"
require_cmd kubectl python3
require_cluster
exec python3 "$ROOT/scripts/openchoreo/credentials.py" show "$@"
