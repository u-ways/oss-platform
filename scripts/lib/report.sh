# shellcheck shell=bash
# PASS/WARN/FAIL reporting for scripts that run many checks (check-lint, verify-<layer>).
#
#   check <name> <command…>       run the command; print "PASS <name>", or "FAIL <name>: <reason>"
#                                 with the first non-blank line of its output as the reason
#   warn_check <name> <command…>  the same, but a failure prints WARN and does not fail the run
#   report_exit                   print "<passed> passed, <failed> failed" and return 1 if
#                                 anything failed
#
# Neither check stops the run. The full output of a failed command, when it has more than one
# line, goes to stderr, indented.
# The command runs where errexit is off (it is on the left of ||), so a function used as a
# check must return non-zero itself when it finds a problem.

REPORT_PASSED=0
REPORT_FAILED=0
REPORT_WARNED=0

_report_run() {
  local level=$1 name=$2 out status=0 reason
  shift 2
  out="$("$@" 2>&1)" || status=$?
  if ((status == 0)); then
    printf 'PASS %s\n' "$name"
    REPORT_PASSED=$((REPORT_PASSED + 1))
    return 0
  fi
  reason="$(printf '%s\n' "$out" | sed -n '/[^[:space:]]/{s/^[[:space:]]*//;p;q;}')"
  [[ -n "$reason" ]] || reason="exit status $status"
  printf '%s %s: %s\n' "$level" "$name" "$reason"
  if [[ "$out" == *$'\n'* ]]; then
    printf '%s\n' "$out" | sed 's/^/    /' >&2
  fi
  if [[ "$level" == WARN ]]; then
    REPORT_WARNED=$((REPORT_WARNED + 1))
  else
    REPORT_FAILED=$((REPORT_FAILED + 1))
  fi
  return 0
}

check() {
  _report_run FAIL "$@"
}

warn_check() {
  _report_run WARN "$@"
}

report_exit() {
  local summary="$REPORT_PASSED passed, $REPORT_FAILED failed"
  ((REPORT_WARNED == 0)) || summary+=", $REPORT_WARNED warned"
  printf '%s\n' "$summary"
  ((REPORT_FAILED == 0))
}
