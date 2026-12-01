#!/usr/bin/env bats
# Tests for scripts/lib/report.sh.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/report.sh
  source "$REPO_ROOT/scripts/lib/report.sh"
}

failing_step() {
  printf '\n  first problem\nsecond problem\n'
  return 1
}

@test "a passing check prints PASS and counts it" {
  check ok true >"$BATS_TEST_TMPDIR/out"
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "PASS ok" ]
  [ "$REPORT_PASSED" -eq 1 ]
  [ "$REPORT_FAILED" -eq 0 ]
}

@test "a failing check prints FAIL with the first non-blank line and keeps going" {
  check broken failing_step >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
  check ok true >>"$BATS_TEST_TMPDIR/out"
  run cat "$BATS_TEST_TMPDIR/out"
  [ "${lines[0]}" = "FAIL broken: first problem" ]
  [ "${lines[1]}" = "PASS ok" ]
  grep -q '^    second problem$' "$BATS_TEST_TMPDIR/err"
  [ "$REPORT_FAILED" -eq 1 ]
  [ "$REPORT_PASSED" -eq 1 ]
}

@test "a silent failure reports its exit status" {
  check quiet false >"$BATS_TEST_TMPDIR/out"
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "FAIL quiet: exit status 1" ]
}

@test "warn_check prints WARN and does not fail the run" {
  warn_check soft failing_step >"$BATS_TEST_TMPDIR/out" 2>/dev/null
  check ok true >/dev/null
  [ "$(head -n1 "$BATS_TEST_TMPDIR/out")" = "WARN soft: first problem" ]
  run report_exit
  [ "$status" -eq 0 ]
  [ "$output" = "1 passed, 0 failed, 1 warned" ]
}

@test "report_exit summarises and returns 1 only when something failed" {
  check ok true >/dev/null
  run report_exit
  [ "$status" -eq 0 ]
  [ "$output" = "1 passed, 0 failed" ]
  check broken false >/dev/null
  run report_exit
  [ "$status" -eq 1 ]
  [ "$output" = "1 passed, 1 failed" ]
}
