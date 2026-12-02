#!/usr/bin/env bash
# Dry-run a compliant replicas-0 Deployment with an image and its commit-sha in a throwaway
# namespace labelled openchoreo.dev/environment=production (design D8, step 5); the namespace is
# deleted on exit.
#
# Usage: scripts/capstone-demo/verify-image-admission.sh <image> <40-hex sha>
# Exit codes: 0 admitted; 1 denied (the message is printed); 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" verify-image-admission "$@"
