# shellcheck shell=bash
# PASS/WARN/FAIL reporting for scripts that run many checks (check-lint, verify-<layer>).
#
#   check <name> <command…>       run the command; print "PASS <name>", or "FAIL <name>: <reason>"
#                                 with the first non-blank line of its output as the reason
#   warn_check <name> <command…>  the same, but a failure prints WARN and does not fail the run
#   skip_check <name> <reason>    print "SKIP <name>: <reason>"; never fails the run
#   report_exit                   print "<passed> passed, <failed> failed" (plus ", <n> warned"
#                                 and ", <n> skipped" when there were any) and return 1 if
#                                 anything failed
#
# Verification rows: when VERIFY_ROWS names a file, every check, warn_check and skip_check also
# appends one JSON line to it, for the aggregate `verify` to read:
#   {"v":1,"check":"<name>","status":"pass|fail|warn|skip","seconds":<n>,"detail":"<reason>"}
# The detail is empty for a pass. Without VERIFY_ROWS nothing is written and the printed output
# is the same. The rows describe the script that was asked for them: a script that runs another
# script reporting through this helper clears the variable for that call
# (VERIFY_ROWS='' <script>), so nested checks never become rows. The variable does not travel
# with delegation (scripts/on-server.sh), so a [server] recipe writes rows only when it runs on
# the server, to a path there.
#
# Neither check stops the run. The full output of a failed command, when it has more than one
# line, goes to stderr, indented.
# The command runs where errexit is off (it is on the left of ||), so a function used as a
# check must return non-zero itself when it finds a problem.

REPORT_PASSED=0
REPORT_FAILED=0
REPORT_WARNED=0
REPORT_SKIPPED=0

# _report_json <text>: the text as a JSON string
_report_json() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  s=${s//[[:cntrl:]]/}
  printf '"%s"' "$s"
}

# _report_row <name> <status> <seconds> <detail>: append a verification row if VERIFY_ROWS is set
_report_row() {
  [[ -n "${VERIFY_ROWS:-}" ]] || return 0
  printf '{"v":1,"check":%s,"status":"%s","seconds":%d,"detail":%s}\n' \
    "$(_report_json "$1")" "$2" "$3" "$(_report_json "$4")" >>"$VERIFY_ROWS"
}

_report_run() {
  local level=$1 name=$2 out status=0 reason start=$SECONDS
  shift 2
  out="$("$@" 2>&1)" || status=$?
  if ((status == 0)); then
    printf 'PASS %s\n' "$name"
    REPORT_PASSED=$((REPORT_PASSED + 1))
    _report_row "$name" pass $((SECONDS - start)) ""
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
    _report_row "$name" warn $((SECONDS - start)) "$reason"
  else
    REPORT_FAILED=$((REPORT_FAILED + 1))
    _report_row "$name" fail $((SECONDS - start)) "$reason"
  fi
  return 0
}

check() {
  _report_run FAIL "$@"
}

warn_check() {
  _report_run WARN "$@"
}

skip_check() {
  local name=$1 reason=${2:-skipped}
  printf 'SKIP %s: %s\n' "$name" "$reason"
  REPORT_SKIPPED=$((REPORT_SKIPPED + 1))
  _report_row "$name" skip 0 "$reason"
}

report_exit() {
  local summary="$REPORT_PASSED passed, $REPORT_FAILED failed"
  ((REPORT_WARNED == 0)) || summary+=", $REPORT_WARNED warned"
  ((REPORT_SKIPPED == 0)) || summary+=", $REPORT_SKIPPED skipped"
  printf '%s\n' "$summary"
  ((REPORT_FAILED == 0))
}
