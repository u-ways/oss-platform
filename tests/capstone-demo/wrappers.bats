#!/usr/bin/env bats
# Tests for the shell wrappers of scripts/capstone-demo/: each one cds to the repository root and
# execs the standard-library Python with the system python3 (-B, so nothing is written next to the
# code), passing its command and arguments unchanged (add-capstone-demo design D4).
# covers: scripts/capstone-demo/capstone.sh
# covers: scripts/capstone-demo/verify-layers.sh
# covers: scripts/capstone-demo/drill-capstone.sh
# covers: scripts/capstone-demo/verify-image-admission.sh
# covers: scripts/capstone-demo/import-image.sh
# covers: scripts/capstone-demo/run-demo-step.sh

load ../helpers

# A 40-character commit, built here rather than written out in full
SHA="$(printf 'c%.0s' {1..40})"

setup() {
  common_setup
  fake python3 'printf "cwd=%s\n" "$PWD" >>"$CALLS"'
}

wrapper_runs() {
  local script=$1 command=$2
  shift 2
  run "$REPO_ROOT/scripts/capstone-demo/$script" "$@"
  [ "$status" -eq 0 ]
  local want="python3 -B $REPO_ROOT/scripts/capstone-demo/capstone.py $command"
  if (($# > 0)); then want+=" $*"; fi
  grep -qxF "$want" "$CALLS"
  grep -qxF "cwd=$REPO_ROOT" "$CALLS"
}

@test "verify-layers.sh runs the server side of verify with the layer ids" {
  wrapper_runs verify-layers.sh verify-layers platform-foundation capstone
}

@test "drill-capstone.sh runs the drill" {
  wrapper_runs drill-capstone.sh drill
}

@test "verify-image-admission.sh passes the image and commit" {
  wrapper_runs verify-image-admission.sh verify-image-admission \
    "ghcr.io/u-ways/osp-smoke-api:$SHA" "$SHA"
}

@test "import-image.sh passes the image reference" {
  wrapper_runs import-image.sh import-image "ghcr.io/u-ways/osp-smoke-api:$SHA"
}

@test "run-demo-step.sh passes the step" {
  wrapper_runs run-demo-step.sh demo-step denials
}

@test "capstone.sh passes any command, with arguments containing spaces intact" {
  run "$REPO_ROOT/scripts/capstone-demo/capstone.sh" golden-path --confirm=yes "two words"
  [ "$status" -eq 0 ]
  grep -qxF "python3 -B $REPO_ROOT/scripts/capstone-demo/capstone.py golden-path --confirm=yes two words" "$CALLS"
}

@test "the python3 exit status is the wrapper's" {
  fake python3 'exit 7'
  run "$REPO_ROOT/scripts/capstone-demo/drill-capstone.sh"
  [ "$status" -eq 7 ]
}

@test "the real entry point rejects an unknown command with exit 2" {
  rm "$BATS_TEST_TMPDIR/bin/python3"
  run "$REPO_ROOT/scripts/capstone-demo/capstone.sh" no-such-command
  [ "$status" -eq 2 ]
}

@test "verify rejects an unknown layer before running anything" {
  rm "$BATS_TEST_TMPDIR/bin/python3"
  run "$REPO_ROOT/scripts/capstone-demo/capstone.sh" verify guardrail
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown verify layer(s): guardrail"* ]]
  [[ "$output" == *"policy-guardrails"* ]]
}
