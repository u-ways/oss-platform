#!/usr/bin/env bash
# Run every lint step, report PASS or FAIL per step, and fail if any step failed. A failing
# step never stops the others.
#
# Usage: scripts/check-lint.sh [step…]   (no step: all of them, in the order below)
# Steps: see STEPS. Files come from git (tracked plus untracked-but-not-ignored), so ignored
#   and vendored paths are never linted.
# Environment: PATH must reach the pinned tools (just install-tools; the justfile puts
#   .tools/bin first).
# Exit codes: 0 every step passed; 1 a step failed or an unknown step was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/report.sh"

export OPENSPEC_TELEMETRY=0 OPENSPEC_NO_UPDATE_CHECK=1

STEPS=(shellcheck openspec)

cd "$ROOT"

# list_files <pathspec>…: existing tracked or untracked-but-not-ignored files, one per line
list_files() {
  local f
  git ls-files --cached --others --exclude-standard -- "$@" | sort -u | while IFS= read -r f; do
    if [[ -e "$f" ]]; then printf '%s\n' "$f"; fi
  done
}

# need <cmd>…: fail the step, naming the command, when a tool is missing
need() {
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      printf '%s not found on PATH; run just install-tools\n' "$cmd"
      return 1
    fi
  done
}

step_shellcheck() {
  local files=()
  need shellcheck || return 1
  mapfile -t files < <(list_files '*.sh' '*.bash' '*.bats' 'versions.env')
  ((${#files[@]} > 0)) || return 0
  shellcheck --severity=style --external-sources "${files[@]}"
}

step_openspec() {
  need openspec || return 1
  [[ -d openspec ]] || return 0
  openspec validate --all --strict --no-interactive
}

steps=("$@")
if ((${#steps[@]} == 0)); then
  steps=("${STEPS[@]}")
fi
for step in "${steps[@]}"; do
  [[ " ${STEPS[*]} " == *" $step "* ]] || die "unknown step '$step' (steps: ${STEPS[*]})"
done

for step in "${steps[@]}"; do
  check "$step" "step_${step//-/_}"
done
report_exit
