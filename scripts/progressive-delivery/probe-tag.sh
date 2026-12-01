#!/usr/bin/env bash
# Print the probe image's tag (design D9 of add-progressive-delivery): the first 40 hex
# characters of a SHA-256 over every file that goes into the image (path and content, in byte
# order, so the order files were written in does not matter) and the two pinned build images.
# It has the 40-hex form the guardrails' coverage contract needs for commit-sha and is known
# before a commit exists. It is a source digest, not a git commit.
#
# Usage: scripts/progressive-delivery/probe-tag.sh
# Environment: OSS_PD_ROOT (another tree, tests), OSS_PLATFORM_VERSIONS_FILE (tests)
# Output: the tag on stdout.
# Exit codes: 0 printed; 1 a pin or the probe's sources are missing.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

(($# == 0)) || die "usage: probe-tag.sh"
load_versions ROLLOUT_PROBE_GO_IMAGE ROLLOUT_PROBE_BASE_IMAGE
require_cmd sha256sum
mapfile -t files < <(probe_inputs)
[[ " ${files[*]} " == *" Dockerfile "* && " ${files[*]} " == *" main.go "* ]] ||
  die "the probe's sources are missing from $PROBE_DIR"
{
  for f in "${files[@]}"; do
    printf 'file %s %s\n' "$f" "$(sha256sum <"$PROBE_DIR/$f" | cut -d' ' -f1)"
  done
  printf 'ROLLOUT_PROBE_GO_IMAGE=%s\n' "$ROLLOUT_PROBE_GO_IMAGE"
  printf 'ROLLOUT_PROBE_BASE_IMAGE=%s\n' "$ROLLOUT_PROBE_BASE_IMAGE"
} | sha256sum | cut -c1-40
