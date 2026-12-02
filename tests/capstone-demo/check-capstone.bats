#!/usr/bin/env bats
# Tests for scripts/capstone-demo/check-capstone.sh: it runs the named checks, or all four, reports
# one PASS or FAIL line each through scripts/lib/report.sh, and fails on an unknown check.

load ../helpers

setup() {
  common_setup
}

@test "an unknown check fails and names the valid ones" {
  run "$REPO_ROOT/scripts/capstone-demo/check-capstone.sh" spelling
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL spelling: unknown check (one of: unittest lint types documents)"* ]]
}

@test "the document checks pass on the committed tree" {
  run "$REPO_ROOT/scripts/capstone-demo/check-capstone.sh" documents
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS documents"* ]]
  [[ "$output" == *"1 passed, 0 failed"* ]]
}
