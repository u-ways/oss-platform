#!/usr/bin/env bats
# Tests for scripts/check-workflows.sh against scratch workflows.

load helpers

SHA=3d3c42e5aac5ba805825da76410c181273ba90b1

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/.github"
  mkdir -p "$FIX/workflows"
  cp "$REPO_ROOT/.github/actionlint.yaml" "$FIX/"
}

# workflow <body>: a workflow with top-level permissions: {} and the given jobs block
workflow() {
  printf 'name: "Test"\non:\n  pull_request:\npermissions: {}\njobs:\n%s\n' "$1" >"$FIX/workflows/test.yml"
}

runner_job() {
  cat <<JOB
  check:
    runs-on: ${1:-ubuntu-26.04}
    timeout-minutes: 15
    permissions:
      contents: read # read the repository
    steps:
      - uses: actions/checkout@$SHA # v7.0.1
        with:
          persist-credentials: false
      - run: echo ok
JOB
}

check_workflows() {
  "$REPO_ROOT/scripts/check-workflows.sh" "$FIX/workflows"
}

@test "the repository's workflows pass" {
  run "$REPO_ROOT/scripts/check-workflows.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a conforming runner job passes" {
  workflow "$(runner_job)"
  run check_workflows
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "an action pinned by tag is named" {
  workflow "$(runner_job | sed "s|actions/checkout@$SHA # v7.0.1|actions/checkout@v7|")"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job check: step 1: actions/checkout@v7 must be local (./…) or pinned"* ]]
}

@test "a SHA-pinned action without a version comment is named" {
  workflow "$(runner_job | sed "s| # v7.0.1||")"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"step 1: actions/checkout@$SHA must be local"* ]]
}

@test "a local action passes without a pin" {
  workflow "$(runner_job)
      - uses: ./.github/actions/thing"
  run check_workflows
  [ "$status" -eq 0 ]
}

@test "a runner job without a timeout is named" {
  workflow "$(runner_job | sed '/timeout-minutes/d')"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job check: a runner job must set timeout-minutes"* ]]
}

@test "runner labels missing from actionlint.yaml are named with the job" {
  workflow "$(runner_job ubuntu-24.04)"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job check: runner label ubuntu-24.04 is not listed in .github/actionlint.yaml"* ]]
  workflow "$(runner_job ubuntu-latest)"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job check: runner label ubuntu-latest is not listed"* ]]
}

@test "a -latest label in actionlint.yaml is rejected" {
  printf 'self-hosted-runner:\n  labels:\n    - ubuntu-latest\n' >"$FIX/actionlint.yaml"
  workflow "$(runner_job ubuntu-latest)"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"runner label ubuntu-latest ends in -latest"* ]]
}

@test "a workflow without top-level permissions: {} is named" {
  workflow "$(runner_job)"
  sed -i '/^permissions: {}$/d' "$FIX/workflows/test.yml"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"test.yml: top-level permissions must be {}"* ]]
  sed -i 's/^jobs:$/permissions: read-all\njobs:/' "$FIX/workflows/test.yml"
  run check_workflows
  [ "$status" -eq 1 ]
}

@test "a permission without a comment is named" {
  workflow "$(runner_job | sed 's/contents: read # read the repository/contents: read/')"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job check: permission contents has no comment saying why"* ]]
}

@test "empty job permissions need no comment" {
  workflow "$(runner_job | sed 's/^    permissions:$/    permissions: {}/; /contents: read/d')"
  run check_workflows
  [ "$status" -eq 0 ]
}

@test "a checkout that persists credentials is named" {
  workflow "$(runner_job | sed '/with:/d; /persist-credentials/d')"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"step 1: actions/checkout must set persist-credentials: false"* ]]
}

@test "a reusable caller pinned by SHA with a comment and permissions passes" {
  workflow "  security:
    uses: u-ways/oss-security-workflows/.github/workflows/security.yml@$SHA # v1.0.0
    permissions:
      contents: read # check out the code"
  run check_workflows
  [ "$status" -eq 0 ]
}

@test "a reusable caller with a tag ref, no permissions or a runner setting fails" {
  workflow "  security:
    uses: u-ways/oss-security-workflows/.github/workflows/security.yml@v1
    runs-on: ubuntu-26.04
    timeout-minutes: 10"
  run check_workflows
  [ "$status" -eq 1 ]
  [[ "$output" == *"job security: reusable workflow u-ways/oss-security-workflows/.github/workflows/security.yml@v1 must be pinned"* ]]
  [[ "$output" == *"job security: a reusable-workflow caller must set permissions explicitly"* ]]
  [[ "$output" == *"job security: a reusable-workflow caller must not set runs-on"* ]]
  [[ "$output" == *"job security: a reusable-workflow caller must not set timeout-minutes"* ]]
}
