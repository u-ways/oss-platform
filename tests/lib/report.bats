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

@test "skip_check prints SKIP with its reason and never fails the run" {
  skip_check later "no cluster yet" >"$BATS_TEST_TMPDIR/out"
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "SKIP later: no cluster yet" ]
  run report_exit
  [ "$status" -eq 0 ]
  [ "$output" = "0 passed, 0 failed, 1 skipped" ]
}

@test "report_exit returns 0 after only PASS, WARN and SKIP lines and 1 after any FAIL" {
  check ok true >/dev/null
  warn_check soft false >/dev/null
  skip_check later "not yet" >/dev/null
  run report_exit
  [ "$status" -eq 0 ]
  [ "$output" = "1 passed, 0 failed, 1 warned, 1 skipped" ]
  check broken false >/dev/null
  run report_exit
  [ "$status" -eq 1 ]
}

@test "with VERIFY_ROWS set, two checks append exactly two valid JSON rows" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  check ok true >/dev/null
  skip_check later "not installed" >/dev/null
  [ "$(wc -l <"$VERIFY_ROWS")" -eq 2 ]
  run jq -c '[.v, .check, .status, (.seconds | type), .detail]' "$VERIFY_ROWS"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[1,"ok","pass","number",""]' ]
  [ "${lines[1]}" = '[1,"later","skip","number","not installed"]' ]
  run report_exit
  [ "$status" -eq 0 ]
}

@test "a failure's reason lands in its row as valid JSON, quotes and backslashes included" {
  export VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl"
  check broken bash -c 'printf "%s\n" "a \"quoted\" \\ path	with tab"; exit 1' >/dev/null 2>&1
  warn_check soft false >/dev/null
  run jq -r '.status + "|" + .detail' "$VERIFY_ROWS"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(printf 'fail|a "quoted" \\ path\twith tab')" ]
  [ "${lines[1]}" = "warn|exit status 1" ]
}

@test "without VERIFY_ROWS no file is written and the output is byte-identical" {
  run_sequence() {
    check ok true
    check broken failing_step 2>/dev/null
    warn_check soft false
    skip_check later "not yet"
    report_exit || true
  }
  unset VERIFY_ROWS
  mkdir "$BATS_TEST_TMPDIR/cwd"
  cd "$BATS_TEST_TMPDIR/cwd"
  without="$(run_sequence)"
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/cwd")" ]
  REPORT_PASSED=0 REPORT_FAILED=0 REPORT_WARNED=0 REPORT_SKIPPED=0
  with="$(VERIFY_ROWS="$BATS_TEST_TMPDIR/rows.jsonl" run_sequence)"
  [ "$without" = "$with" ]
  [ "$(wc -l <"$BATS_TEST_TMPDIR/rows.jsonl")" -eq 4 ]
}
