#!/usr/bin/env bash
# Start ThunderID over (docs/platform-core.md "Runbooks"): uninstall release thunder, delete its
# claims, then run the identity and control-plane phases again. ThunderID runs its bootstrap only
# on a first install, so this is also how a first install that failed half-way is repaired.
# Users get the passwords that Secret oss-platform-system/openchoreo-credentials holds.
#
# Usage: scripts/openchoreo/reset-identity.sh
# Output: the steps on stderr, then those of install-openchoreo.sh.
# Exit codes: 0 ThunderID was reinstalled; 1 the cluster is not the platform's, another install
#   or reset holds the lock, or a step failed (install-openchoreo.sh names the phase).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

(($# == 0)) || die "usage: reset-identity.sh"
load_versions
require_cmd kubectl helm flock
require_cluster
oc_install_lock
log "==> reset identity"
oc_uninstall thunder 5m
exec "$ROOT/scripts/openchoreo/install-openchoreo.sh" identity control-plane
