#!/usr/bin/env bash
# Squash-merge a pull request only when every required check passed on its head commit
# (design D12). The required checks are read from GitHub's rules for the base branch, not
# from this checkout. The merge request is bound to the head commit that was checked
# (--match-head-commit), and goes through auto-merge, which GitHub completes only when the
# rules pass.
#
# Usage: scripts/merge-pr.sh <number>
# Environment: OSS_PLATFORM_REPO (owner/name; default: gh repo view); GH_TOKEN or a gh login
# Exit codes: 0 merged or auto-merge enabled; 1 refused (closed, draft, a required check not
#   green, another check failed, or no required checks on the base branch); 75 the branch was
#   behind and has been updated: re-run once the checks pass.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh jq

[[ $# -eq 1 && "$1" =~ ^[0-9]+$ ]] || die "usage: merge-pr.sh <pull request number>"
number=$1
repo="${OSS_PLATFORM_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"

pr="$(gh pr view "$number" --repo "$repo" --json state,isDraft,headRefOid,mergeStateStatus,baseRefName)"
state="$(jq -r .state <<<"$pr")"
sha="$(jq -r .headRefOid <<<"$pr")"
base="$(jq -r .baseRefName <<<"$pr")"
[[ "$state" == OPEN ]] || die "pull request #$number is $state, not open; nothing merged"
[[ "$(jq -r .isDraft <<<"$pr")" == false ]] || die "pull request #$number is a draft; nothing merged"

required="$(gh api "repos/$repo/rules/branches/$base" |
  jq -c '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]]')"
[[ "$(jq length <<<"$required")" -gt 0 ]] ||
  die "$base has no required status checks on GitHub (run just apply-rulesets); nothing merged"

runs="$(gh api --paginate "repos/$repo/commits/$sha/check-runs?filter=latest" | jq -s '[.[].check_runs[]]')"

# One problem per line: each required check needs a completed, successful run from its app,
# and no other run may have failed.
problems="$(jq -nr --argjson required "$required" --argjson runs "$runs" --arg sha "$sha" '
  ( $required[] as $check
    | [ $runs[] | select(.name == $check.context
          and (($check.integration_id // null) == null or .app.id == $check.integration_id)) ] as $mine
    | if ($mine | length) == 0 then "required check \($check.context) has no run on \($sha)"
      elif ($mine | any(.status == "completed" and .conclusion == "success")) then empty
      elif ($mine | any(.status != "completed")) then "required check \($check.context) is still \($mine[0].status) on \($sha)"
      else "required check \($check.context) concluded \($mine[0].conclusion) on \($sha)"
      end ),
  ( $runs[]
    | select(.status == "completed"
        and (.conclusion | IN("failure", "timed_out", "cancelled", "action_required")))
    | select(.name as $name | $required | map(.context) | index($name) | not)
    | "check \(.name) concluded \(.conclusion) on \($sha)" )')"
if [[ -n "$problems" ]]; then
  printf '%s\n' "$problems" >&2
  die "refusing to merge pull request #$number; nothing merged"
fi

if [[ "$(jq -r .mergeStateStatus <<<"$pr")" == BEHIND ]]; then
  gh pr update-branch "$number" --repo "$repo"
  die 75 "pull request #$number was behind $base: branch updated; re-run once the checks pass"
fi

gh pr merge "$number" --repo "$repo" --squash --auto --match-head-commit "$sha"
