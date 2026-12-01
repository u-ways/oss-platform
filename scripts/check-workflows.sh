#!/usr/bin/env bash
# Check the GitHub Actions conventions that actionlint does not (design D8):
#   - every workflow sets top-level permissions: {}
#   - every job-level permission carries a line comment saying why ({} needs none)
#   - a runner job (runs-on) sets timeout-minutes and uses one label listed under
#     self-hosted-runner.labels in actionlint.yaml, none of which may end in -latest
#   - a reusable-workflow caller (uses) sets no runs-on or timeout-minutes, pins
#     owner/repo/path@<40 hex> with a "# v…" comment, and sets its permissions explicitly
#   - every step uses: is local (./…) or owner/repo[/path]@<40 hex> with a "# v…" comment
#   - every actions/checkout step sets persist-credentials: false
#
# Usage: scripts/check-workflows.sh [workflows-dir]   (default .github/workflows; the
#   runner labels come from actionlint.yaml in the folder above it)
# Output: one "<file>: job <id>: <problem>" line per problem on stdout.
# Exit codes: 0 no problem; 1 problems found.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd yq

dir="${1:-$ROOT/.github/workflows}"
config="$(dirname "$dir")/actionlint.yaml"
problems=0
problem() {
  printf '%s\n' "$*"
  problems=$((problems + 1))
}
display() {
  printf '%s' "${1#"$ROOT"/}"
}

labels=()
if [[ -f "$config" ]]; then
  mapfile -t labels < <(yq -r '.self-hosted-runner.labels[]? // ""' "$config")
fi
for label in "${labels[@]}"; do
  [[ "$label" != *-latest ]] || problem "$(display "$config"): runner label $label ends in -latest; pin an image version"
done

PIN='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/[^@]+)?@[0-9a-f]{40}$'
REUSABLE='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/[^@]+@[0-9a-f]{40}$'

shopt -s nullglob
for file in "$dir"/*.yml "$dir"/*.yaml; do
  f="$(display "$file")"
  q() { yq -r "$1" "$file"; }

  if [[ "$(q '.permissions | tag')" != '!!map' || "$(q '.permissions | length')" != 0 ]]; then
    problem "$f: top-level permissions must be {} (grant permissions per job)"
  fi

  mapfile -t jobs < <(q '.jobs // {} | keys | .[]')
  for job in "${jobs[@]}"; do
    export J="$job"
    jq_job='.jobs[strenv(J)]'
    perm_tag="$(q "$jq_job.permissions | tag")"
    case "$perm_tag" in
      '!!map')
        while IFS= read -r scope; do
          [[ -z "$scope" ]] || problem "$f: job $job: permission $scope has no comment saying why"
        done < <(q "$jq_job.permissions | to_entries[] | select((.value | line_comment) == \"\") | .key")
        ;;
      '!!null') ;;
      *) problem "$f: job $job: permissions must be a map of scopes, each with a comment" ;;
    esac

    if [[ "$(q "$jq_job | has(\"uses\")")" == true ]]; then
      uses="$(q "$jq_job.uses")"
      comment="$(q "$jq_job.uses | line_comment")"
      [[ "$(q "$jq_job | has(\"runs-on\")")" == false ]] || problem "$f: job $job: a reusable-workflow caller must not set runs-on"
      [[ "$(q "$jq_job | has(\"timeout-minutes\")")" == false ]] || problem "$f: job $job: a reusable-workflow caller must not set timeout-minutes"
      if [[ "$uses" != ./* ]] && ! [[ "$uses" =~ $REUSABLE && "$comment" =~ ^v[0-9] ]]; then
        problem "$f: job $job: reusable workflow $uses must be pinned as owner/repo/path@<40-character commit SHA> with a # v… comment"
      fi
      [[ "$perm_tag" != '!!null' ]] || problem "$f: job $job: a reusable-workflow caller must set permissions explicitly"
    elif [[ "$(q "$jq_job | has(\"runs-on\")")" == true ]]; then
      [[ "$(q "$jq_job | has(\"timeout-minutes\")")" == true ]] || problem "$f: job $job: a runner job must set timeout-minutes"
      runs_on="$(q "$jq_job.runs-on")"
      if [[ "$(q "$jq_job.runs-on | tag")" != '!!str' || " ${labels[*]} " != *" $runs_on "* ]]; then
        problem "$f: job $job: runner label ${runs_on//$'\n'/ } is not listed in .github/actionlint.yaml"
      fi
    fi

    while IFS=$'\t' read -r index uses comment persist; do
      [[ -n "$index" ]] || continue
      if [[ "$uses" == docker://* ]] || ! [[ "$uses" == ./* || ("$uses" =~ $PIN && "$comment" =~ ^v[0-9]) ]]; then
        problem "$f: job $job: step $((index + 1)): $uses must be local (./…) or pinned as owner/repo@<40-character commit SHA> with a # v… comment"
      fi
      if [[ "$uses" == actions/checkout@* && "$persist" != false ]]; then
        problem "$f: job $job: step $((index + 1)): actions/checkout must set persist-credentials: false"
      fi
    done < <(q "($jq_job.steps // []) | to_entries[] | select(.value | has(\"uses\")) |
      [(.key | tostring), .value.uses, ((.value.uses | line_comment) as \$c | if \$c == \"\" then \"-\" else \$c end),
       (.value.with[\"persist-credentials\"] | tostring)] | @tsv")
  done
done

((problems == 0))
