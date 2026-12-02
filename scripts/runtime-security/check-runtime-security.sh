#!/usr/bin/env bash
# The offline checks of the runtime-security layer (design D13 of add-runtime-security), part of
# `just check` and CI. No cluster is needed. The chart archive, the stable rules file and the
# pinned Falco image are the only downloads, and only when the caches are cold. Every check runs,
# even after another fails.
#
# Usage: scripts/runtime-security/check-runtime-security.sh [--no-bats] [check…]   (default: all)
# Checks:
#   pins      the layer's keys in versions.env are present and well formed, and helm and yq are
#             in both tool groups
#   lint      lint-falco-rules.sh on the platform rules file (needs docker)
#   unittest  python3 -m unittest over tests/runtime-security (the alert formatter and the live
#             checks' logic); fails on zero tests
#   bats      bats tests/runtime-security (pins, namespaces, rules lint, render, and one file per
#             recipe script); fails on zero tests
# Options: --no-bats leaves out the bats check (its own tests call the script this way)
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

CHECKS=(pins lint unittest bats)
TESTS_DIR="${RS_TESTS_DIR:-$ROOT/tests/runtime-security}"

check_pins() {
  local key status=0 group
  load_versions
  for key in "${RS_KEYS[@]}"; do
    [[ -n "${!key:-}" ]] || { printf 'versions.env: missing %s\n' "$key"; status=1; }
  done
  ((status == 0)) || return 1
  for key in FALCO_CHART_SHA256 FALCO_RULES_FILE_SHA256; do
    [[ "${!key}" =~ ^[0-9a-f]{64}$ ]] || { printf 'versions.env: %s must be 64 lower-case hex digits\n' "$key"; status=1; }
  done
  for key in FALCO_IMAGE_DIGEST FALCOCTL_IMAGE_DIGEST FALCOSIDEKICK_IMAGE_DIGEST; do
    [[ "${!key}" =~ ^sha256:[0-9a-f]{64}$ ]] || { printf 'versions.env: %s must be sha256:<64 lower-case hex digits>\n' "$key"; status=1; }
  done
  for key in FALCO_CHART_VERSION FALCO_VERSION FALCOCTL_VERSION FALCOSIDEKICK_VERSION; do
    [[ "${!key}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { printf 'versions.env: %s=%s must be a bare version N.N.N\n' "$key" "${!key}"; status=1; }
  done
  for key in FALCO_RULES_REF FALCO_CONTAINER_PLUGIN_REF FALCO_TEST_IMAGE; do
    [[ "${!key}" =~ ^[^@[:space:]]+:[^@:/[:space:]]+@sha256:[0-9a-f]{64}$ ]] ||
      { printf 'versions.env: %s must be <repository>:<tag>@sha256:<64 hex digits>\n' "$key"; status=1; }
  done
  [[ "$FALCO_CHART_REPO" =~ ^https:// && "$FALCO_RULES_FILE_URL" =~ ^https:// ]] ||
    { printf 'versions.env: FALCO_CHART_REPO and FALCO_RULES_FILE_URL must be https URLs\n'; status=1; }
  for group in TOOLS_CHECK TOOLS_SERVER; do
    for key in helm yq; do
      [[ " ${!group:-} " == *" $key "* ]] || { printf 'versions.env: %s is not in %s\n' "$key" "$group"; status=1; }
    done
  done
  return "$status"
}

check_lint() {
  "$ROOT/scripts/runtime-security/lint-falco-rules.sh" >/dev/null
}

check_unittest() {
  local out status=0
  require_cmd python3 yq
  out="$(python3 -B -m unittest discover -s "$TESTS_DIR" -p 'test_*.py' 2>&1)" || status=$?
  if grep -qE '^Ran 0 tests' <<<"$out"; then
    printf 'unittest found no tests in %s\n' "$TESTS_DIR"
    return 1
  fi
  ((status == 0)) || { printf '%s\n' "$out"; return 1; }
}

check_bats() {
  local count out
  require_cmd bats
  count="$(bats --count "$TESTS_DIR" 2>/dev/null)" || count=0
  [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]] || { printf 'bats found no tests in %s\n' "$TESTS_DIR"; return 1; }
  out="$(bats "$TESTS_DIR" 2>&1)" || {
    grep -E '^not ok' <<<"$out" || true
    printf '%s\n' "$out"
    return 1
  }
}

run_bats=1
selected=()
for arg in "$@"; do
  case "$arg" in
    --no-bats) run_bats="" ;;
    *) selected+=("$arg") ;;
  esac
done
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
for name in "${selected[@]}"; do
  if [[ " ${CHECKS[*]} " != *" $name "* ]]; then
    printf 'FAIL %s: unknown check (known: %s)\n' "$name" "${CHECKS[*]}"
    REPORT_FAILED=$((REPORT_FAILED + 1))
    continue
  fi
  if [[ "$name" == bats && -z "$run_bats" ]]; then continue; fi
  check "$name" "check_${name//-/_}"
done
report_exit
