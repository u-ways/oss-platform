#!/usr/bin/env bash
# Run the team layer's offline tests (add-team-tenancy): the unittest modules of
# tests/team-tenancy (model, schema parity, planning, adapters, reporting and manifests) with the
# tools/ Python, then the bats tests of the layer's scripts.
#
# Usage: scripts/team-tenancy/test-team-model.sh [unittest|bats]…   (default: both)
# Exit codes: 0 every test passed; 1 a test failed, or a suite found no tests.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

TESTS_DIR="${TT_TESTS_DIR:-$ROOT/tests/team-tenancy}"
python="${TT_TEST_PYTHON:-$ROOT/tools/.venv/bin/python}"
[[ -x "$python" ]] || python=python3

run_unittest() {
  local out status=0
  out="$("$python" -B -m unittest discover -s "$TESTS_DIR" -p 'test_*.py' 2>&1)" || status=$?
  if grep -qE '^Ran 0 tests' <<<"$out"; then
    printf 'unittest found no tests in %s\n' "$TESTS_DIR" >&2
    return 1
  fi
  printf '%s\n' "$out" | tail -n 3
  if ((status != 0)); then
    printf '%s\n' "$out" >&2
    return 1
  fi
}

run_bats() {
  local count
  require_cmd bats
  count="$(bats --count "$TESTS_DIR" 2>/dev/null)" || count=0
  [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]] || {
    printf 'bats found no tests in %s\n' "$TESTS_DIR" >&2
    return 1
  }
  bats "$TESTS_DIR"
}

suites=("$@")
((${#suites[@]} > 0)) || suites=(unittest bats)
for suite in "${suites[@]}"; do
  case "$suite" in
    unittest) run_unittest ;;
    bats) run_bats ;;
    *) die "unknown suite '$suite' (unittest or bats)" ;;
  esac
done
