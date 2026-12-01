#!/usr/bin/env bash
# Deploy the probe workload (platform/foundation/probe.yaml, design D10) and wait until it is
# Available and answers on its host port. A [server] recipe: it runs on the server. The
# manifest's image token is replaced with PROBE_IMAGE from versions.env; the image is pulled
# anonymously, with no pull secret.
#
# Usage: scripts/foundation/deploy-probe.sh
# Exit codes: 0 the probe is Available; 1 the cluster is missing or the probe did not start.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

MANIFEST="$ROOT/platform/foundation/probe.yaml"
PROBE_NAMESPACE=oss-platform-probe

load_versions PROBE_IMAGE
require_cluster
sed "s|@@PROBE_IMAGE@@|$PROBE_IMAGE|g" "$MANIFEST" | kubectl apply --field-manager=oss-platform -f - >&2
wait_for_deployments "$PROBE_NAMESPACE" probe
# The NodePort can lag the pod by a moment, so wait until the host path answers too.
ports_load || die "the port registry is malformed (see above)"
wait_for_http "http://127.0.0.1:$(ports_field probe server)/healthz"
log "the probe is Available in $PROBE_NAMESPACE and answers on 127.0.0.1:$(ports_field probe server)"
