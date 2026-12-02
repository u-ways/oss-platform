#!/usr/bin/env bash
# Render the team files into the canonical snapshot (design D12 of add-team-tenancy): read every
# teams/*.yaml with the pinned yq, validate with the controller's model (standard library only, so
# it runs on the server without the check toolchain), and print the snapshot's SHA-256 on the first
# line and the canonical snapshot on the second. With --validate, print one "valid: <name>" line
# per team instead ("no teams" for an empty folder, which is valid; only publishing refuses it).
#
# Usage: scripts/team-tenancy/render-source.sh [--validate] [teams-dir]   (default: teams/)
# Exit codes: 0 valid; 1 a file breaks a rule (each problem on stderr, naming the file and field),
#   the folder holds *.yml or YAML in a subfolder, or (without --validate) it holds no team file.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

tt_render "$@"
