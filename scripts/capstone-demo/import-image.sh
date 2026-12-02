#!/usr/bin/env bash
# Import an image from the server's Docker image store into the cluster with k3d (the opt-in
# relay of design D9). The server never holds a GitHub credential: the workstation streams the image.
#
# Usage: scripts/capstone-demo/import-image.sh <ghcr.io/u-ways/<app>:<40-hex sha>>
# Exit codes: 0 imported; 1 k3d failed or the image is not in Docker; 2 usage.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

cd "$ROOT"
exec python3 -B "$ROOT/scripts/capstone-demo/capstone.py" import-image "$@"
