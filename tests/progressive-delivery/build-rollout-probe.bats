#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/build-rollout-probe.sh with a fake docker: the test stage
# first, its coverage, then one single-manifest image tagged with probe-tag.sh.

load ../helpers
load fixture

setup() {
  pd_setup
  # The fake writes the coverage file where --output points, like the coverage target does.
  fake docker '
for a in "$@"; do
  case "$a" in
    type=local,dest=*) dest="${a#type=local,dest=}"; printf "%s\n" "${FAKE_COVERAGE:-91.5}" >"$dest/coverage.txt" ;;
  esac
done
exit "${FAKE_DOCKER_STATUS:-0}"'
}

@test "it tests, then builds the tagged image without provenance or SBOM and prints the result" {
  tag="$("$REPO_ROOT/scripts/progressive-delivery/probe-tag.sh")"
  run --separate-stderr "$REPO_ROOT/scripts/progressive-delivery/build-rollout-probe.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'coverage=91.5\ntag=%s\nimage=ghcr.io/u-ways/oss-platform/rollout-probe:%s' "$tag" "$tag")" ]
  [ "$(grep -c '^docker build' "$CALLS")" -eq 2 ]
  head -1 "$CALLS" | grep -q -- '--target coverage'
  tail -1 "$CALLS" | grep -q -- "--provenance=false --sbom=false"
  tail -1 "$CALLS" | grep -q -- "-t ghcr.io/u-ways/oss-platform/rollout-probe:$tag"
  grep -q -- "--build-arg ROLLOUT_PROBE_GO_IMAGE=golang:" "$CALLS"
  grep -q -- "--build-arg ROLLOUT_PROBE_BASE_IMAGE=gcr.io/distroless/" "$CALLS"
}

@test "--test-only runs only the test stage" {
  run --separate-stderr "$REPO_ROOT/scripts/progressive-delivery/build-rollout-probe.sh" --test-only
  [ "$status" -eq 0 ]
  [ "$output" = coverage=91.5 ]
  [ "$(grep -c '^docker build' "$CALLS")" -eq 1 ]
}

@test "a failing test stage stops before the image build" {
  export FAKE_DOCKER_STATUS=1
  run "$REPO_ROOT/scripts/progressive-delivery/build-rollout-probe.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the probe's test stage failed"* ]]
  [ "$(grep -c '^docker build' "$CALLS")" -eq 1 ]
}

@test "a missing coverage figure is an error, and unknown arguments are refused" {
  export FAKE_COVERAGE=lots
  run "$REPO_ROOT/scripts/progressive-delivery/build-rollout-probe.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no coverage figure"* ]]
  run "$REPO_ROOT/scripts/progressive-delivery/build-rollout-probe.sh" --push
  [ "$status" -eq 1 ]
  [[ "$output" == *usage* ]]
}
