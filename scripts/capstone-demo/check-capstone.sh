#!/usr/bin/env bash
# The offline checks of the capstone layer (add-capstone-demo), part of `just check` and CI. No
# cluster, no GitHub and no network are needed. Every check runs, even after another fails; the
# bats tests of the wrappers run with every other bats test in `just check-tests`.
#
# Usage: scripts/capstone-demo/check-capstone.sh [check…]   (default: all)
# Checks:
#   unittest   the unittest modules of tests/capstone-demo (runner, registry, rows, redaction,
#              table, rubric, catalogue, checks, golden path, policy data, drill, demo, evidence,
#              diagram)
#   lint       ruff over scripts/capstone-demo and tests/capstone-demo
#   types      mypy (strict) over scripts/capstone-demo, with tools/pyproject.toml
#   documents  the registry, the catalogue, the generated map in docs/capstone.md, the operator
#              guide, the demo script, the retrospective, the masterplan and its stamp, the ADR
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"

CHECKS=(unittest lint types documents)
VENV="$ROOT/tools/.venv/bin"
SCRIPTS="$ROOT/scripts/capstone-demo"
TESTS="$ROOT/tests/capstone-demo"

python_bin() {
  if [[ -x "$VENV/python" ]]; then printf '%s\n' "$VENV/python"; else printf 'python3\n'; fi
}

check_unittest() {
  local out status=0
  out="$("$(python_bin)" -B -m unittest discover -s "$TESTS" -p 'test_*.py' 2>&1)" || status=$?
  if grep -qE '^Ran 0 tests' <<<"$out"; then
    printf 'unittest found no tests in tests/capstone-demo\n'
    return 1
  fi
  if ((status != 0)); then
    printf '%s\n' "$(grep -E '^(FAIL|ERROR):' <<<"$out" | head -n 5)"
    printf '%s\n' "$out" >&2
    return 1
  fi
}

check_lint() {
  [[ -x "$VENV/ruff" ]] || { printf 'tools/.venv/bin/ruff not found; run just install-tools\n'; return 1; }
  "$VENV/ruff" check --config "$ROOT/tools/pyproject.toml" --no-cache --quiet --output-format=concise "$SCRIPTS" "$TESTS"
}

check_types() {
  [[ -x "$VENV/mypy" ]] || { printf 'tools/.venv/bin/mypy not found; run just install-tools\n'; return 1; }
  MYPYPATH="$SCRIPTS" "$VENV/mypy" --config-file "$ROOT/tools/pyproject.toml" "$SCRIPTS"
}

check_documents() {
  (cd "$ROOT" && "$(python_bin)" -B "$SCRIPTS/capstone.py" check)
}

selected=("$@")
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
for name in "${selected[@]}"; do
  if [[ " ${CHECKS[*]} " != *" $name "* ]]; then
    printf 'FAIL %s: unknown check (one of: %s)\n' "$name" "${CHECKS[*]}"
    REPORT_FAILED=$((REPORT_FAILED + 1))
    continue
  fi
  check "$name" "check_$name"
done
report_exit
