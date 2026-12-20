#!/usr/bin/env bash
# One conditional change to teams-source inside the delegated recipe's lock (ADR 017).
# All arguments are non-secret preconditions. The declaration comes from the synced checkout.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "$0")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

(($# == 9)) || die "usage: just publish-team-lab create|delete TARGET SOURCE_UID VERSION BEFORE_HASH AFTER_HASH FINGERPRINT SESSION EXPIRES"
require_cmd kubectl yq python3
require_cluster
exec python3 -B "$ROOT/scripts/team-tenancy/publish_team_lab.py" "$@"
