#!/usr/bin/env bash
# Test and build the rollout probe image (design D9 of add-progressive-delivery) with Docker, on
# any machine. CI publishes it (.github/workflows/rollout-probe.yml); nothing is built on the
# server. The image is one manifest (--provenance=false --sbom=false), so its digest pin is
# simple.
#
# Usage: scripts/progressive-delivery/build-rollout-probe.sh [--test-only]
#   --test-only  run the Dockerfile's test stage (gofmt, vet, tests, 80% coverage floor) and
#                print the coverage; build no image (just check-progressive-delivery)
# Environment: OSS_PD_ROOT, OSS_PLATFORM_VERSIONS_FILE (tests)
# Output: on stdout, "coverage=<percent>", then (without --test-only) "tag=<tag>" and
#   "image=<repository>:<tag>"; Docker's own output goes to stderr.
# Exit codes: 0 built; 1 the test stage failed, coverage is below 80% or the build failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"

test_only=""
case "${1:-}" in
  "") ;;
  --test-only) test_only=1 ;;
  *) die "usage: build-rollout-probe.sh [--test-only]" ;;
esac
load_versions ROLLOUT_PROBE_GO_IMAGE ROLLOUT_PROBE_BASE_IMAGE
require_cmd docker
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
args=(--build-arg "ROLLOUT_PROBE_GO_IMAGE=$ROLLOUT_PROBE_GO_IMAGE" --build-arg "ROLLOUT_PROBE_BASE_IMAGE=$ROLLOUT_PROBE_BASE_IMAGE")

docker build --progress=plain "${args[@]}" --target coverage --output "type=local,dest=$out" "$PROBE_DIR" >&2 ||
  die "the probe's test stage failed (gofmt, go vet, go test or the 80% coverage floor); see the output above"
coverage="$(cat "$out/coverage.txt")"
[[ "$coverage" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "the test stage wrote no coverage figure"
printf 'coverage=%s\n' "$coverage"
[[ -z "$test_only" ]] || exit 0

tag="$("$ROOT/scripts/progressive-delivery/probe-tag.sh")"
docker build --progress=plain "${args[@]}" --provenance=false --sbom=false \
  --label "org.opencontainers.image.source=https://github.com/u-ways/oss-platform" \
  --label "org.opencontainers.image.description=The canary drill probe of oss-platform's progressive delivery" \
  --label "org.opencontainers.image.licenses=MIT" \
  --label "org.opencontainers.image.revision=$tag" \
  -t "$PROBE_REPOSITORY:$tag" "$PROBE_DIR" >&2 || die "the probe image build failed"
printf 'tag=%s\nimage=%s:%s\n' "$tag" "$PROBE_REPOSITORY" "$tag"
