#!/usr/bin/env bash
# Start OpenSearch over (docs/platform-core.md "Runbooks"): uninstall the logs module, delete its
# claim and Secret opensearch-internal-users, then run the observability-plane phase again,
# which hashes the generated admin password into a new Secret and installs the module afresh.
# OpenSearch reads its users only on its first start, so this is the way to change them. Every
# stored log, trace, event and audit record is lost.
#
# Usage: scripts/openchoreo/reset-opensearch.sh
# Output: the steps on stderr, then those of install-openchoreo.sh.
# Exit codes: 0 OpenSearch was reinstalled; 1 the cluster is not the platform's, another install
#   or reset holds the lock, or a step failed (install-openchoreo.sh names the phase).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

(($# == 0)) || die "usage: reset-opensearch.sh"
load_versions
require_cmd kubectl helm flock
require_cluster
oc_install_lock
log "==> reset OpenSearch"
oc_uninstall observability-logs-opensearch 10m
kubectl -n openchoreo-observability-plane delete secret opensearch-internal-users --ignore-not-found >/dev/null ||
  die "cannot delete Secret openchoreo-observability-plane/opensearch-internal-users"
exec "$ROOT/scripts/openchoreo/install-openchoreo.sh" observability-plane
