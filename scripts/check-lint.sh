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

STEPS=(shellcheck yamllint python actionlint workflows dependabot versions justfile-format justfile-conventions json gitignore script-tests docs openspec)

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

# In .bats files three findings flag the normal way of writing tests and are excluded there:
# every @test runs in a subshell (SC2030, SC2031), and tests write literal shell into fakes
# and fixtures (SC2016).
step_shellcheck() {
  local scripts=() tests=() status=0
  need shellcheck || return 1
  mapfile -t scripts < <(list_files '*.sh' '*.bash' 'versions.env')
  mapfile -t tests < <(list_files '*.bats')
  if ((${#scripts[@]} > 0)); then
    shellcheck --severity=style --external-sources "${scripts[@]}" || status=1
  fi
  if ((${#tests[@]} > 0)); then
    shellcheck --severity=style --external-sources --exclude=SC2016,SC2030,SC2031 "${tests[@]}" || status=1
  fi
  return "$status"
}

# need_venv <tool>: fail the step when the tools/ virtual environment lacks the tool
need_venv() {
  if [[ ! -x "tools/.venv/bin/$1" ]]; then
    printf 'tools/.venv/bin/%s not found; run just install-tools\n' "$1"
    return 1
  fi
}

step_yamllint() {
  local files=()
  need_venv yamllint || return 1
  mapfile -t files < <(list_files '*.yml' '*.yaml')
  ((${#files[@]} > 0)) || return 0
  tools/.venv/bin/yamllint --strict -c .yamllint.yaml "${files[@]}"
}

# ruff with the rules in tools/pyproject.toml, over the Python of the checks and recipes (scripts/
# and tests/); --no-cache leaves no .ruff_cache behind. The osp CLI (cli/) is its own uv project
# for Python 3.14 with its own rules, linted by `just lint-cli` (add-osp-cli design D12).
step_python() {
  local files=()
  need_venv ruff || return 1
  mapfile -t files < <(list_files '*.py' ':!cli/')
  ((${#files[@]} > 0)) || return 0
  tools/.venv/bin/ruff check --config tools/pyproject.toml --no-cache --quiet --output-format=concise "${files[@]}"
}

# actionlint reads .github/actionlint.yaml itself and runs the pinned ShellCheck on run: blocks.
step_actionlint() {
  need actionlint shellcheck || return 1
  [[ -d .github/workflows ]] || return 0
  actionlint
}

step_workflows() {
  need yq || return 1
  [[ -d .github/workflows ]] || return 0
  scripts/check-workflows.sh
}

# The schema, then one uv entry for the folder of every uv.lock.
step_dependabot() {
  local config=.github/dependabot.yml lock dir out status=0 dirs=()
  if [[ ! -f "$config" ]]; then
    if [[ -n "$(list_files 'uv.lock' '*/uv.lock')" ]]; then
      printf '%s is missing, but the repository has uv projects\n' "$config"
      return 1
    fi
    return 0
  fi
  need yq || return 1
  need_venv check-jsonschema || return 1
  if ! out="$(tools/.venv/bin/check-jsonschema --builtin-schema vendor.dependabot "$config" 2>&1)"; then
    printf '%s\n' "$out"
    status=1
  fi
  yq -r '.updates' "$config" >/dev/null || return 1
  mapfile -t dirs < <(yq -r '.updates[] | select(.["package-ecosystem"] == "uv") | ((.directory | select(. != null)), (.directories // [] | .[]))' "$config" |
    sed -e 's|/*$||' -e 's|^$|/|' -e 's|^\([^/]\)|/\1|')
  while IFS= read -r lock; do
    dir="$(dirname "$lock")"
    dir="/${dir#.}"
    dir="${dir%/}"
    [[ -n "$dir" ]] || dir=/
    if [[ " ${dirs[*]} " != *" $dir "* ]]; then
      printf '%s has no Dependabot uv entry for %s\n' "$lock" "$dir"
      status=1
    fi
  done < <(list_files 'uv.lock' '*/uv.lock')
  return "$status"
}

step_versions() {
  scripts/check-versions.sh
}

# Each file on its own: just --fmt --check without --justfile checks only the root file.
step_justfile_format() {
  local file status=0
  need just || return 1
  while IFS= read -r file; do
    if ! just --fmt --check --justfile "$file" >/dev/null 2>&1; then
      printf '%s is not in just'"'"'s canonical format; run just format-justfile\n' "$file"
      just --fmt --check --justfile "$file" 2>&1 || true
      status=1
    fi
  done < <(list_files justfile '*.just')
  return "$status"
}

step_justfile_conventions() {
  need just jq || return 1
  scripts/check-justfile.sh
}

step_json() {
  local file status=0
  need jq || return 1
  while IFS= read -r file; do
    jq empty "$file" >/dev/null 2>&1 || {
      printf '%s is not valid JSON\n' "$file"
      jq empty "$file" 2>&1 || true
      status=1
    }
  done < <(list_files '*.json')
  return "$status"
}

# rsync reads a leading "!" as "clear the rules", not as a negation, so the sync could
# never honour one: reject them.
step_gitignore() {
  local file status=0
  while IFS= read -r file; do
    if grep -n '^!' "$file" | sed "s|^|$file:|;s|\$| (negation patterns are not allowed: the server sync cannot honour them)|" | grep .; then
      status=1
    fi
  done < <(list_files '.gitignore' '*/.gitignore')
  return "$status"
}

# Every scripts/<path>.sh needs tests/<path>.bats, or a "# covers: scripts/<path>.sh" line
# in some tracked .bats file.
step_script_tests() {
  local script expected status=0 covered=()
  mapfile -t covered < <(list_files '*.bats' | while IFS= read -r f; do
    sed -n 's/^# covers: *\(scripts\/[^[:space:]]*\.sh\)[[:space:]]*$/\1/p' "$f"
  done)
  while IFS= read -r script; do
    expected="tests/${script#scripts/}"
    expected="${expected%.sh}.bats"
    [[ -e "$expected" ]] && continue
    [[ " ${covered[*]} " == *" $script "* ]] && continue
    printf '%s has no test: add %s (or a "# covers: %s" line to a .bats file)\n' "$script" "$expected" "$script"
    status=1
  done < <(list_files 'scripts/*.sh')
  return "$status"
}

step_docs() {
  need just || return 1
  scripts/check-docs.sh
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
