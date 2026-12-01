#!/usr/bin/env bash
# Show drift between the managed rulesets on GitHub and .github/rulesets/, and every rule
# bypass recorded on main in the last week (design D10).
#
# Drift compares name, target, enforcement, conditions and bypass_actors, and each rule by
# type, but only the parameter keys the file sets, so defaults GitHub adds later are not
# drift. Rules on GitHub that the file lacks, and managed rulesets missing on GitHub, are
# drift too. An intentional emergency bypass therefore stays visible for a week.
#
# Usage: scripts/diff-rulesets.sh
# Environment: OSS_PLATFORM_REPO (owner/name; default: gh repo view); GH_TOKEN or a gh login
#   that can read the repository's rulesets and rule suites
# Output: "<ruleset>: <path>: file=<x> github=<y>" and "bypass: <actor> <time> <commit>" lines.
# Exit codes: 0 no drift and no bypass; 1 drift, a missing ruleset or a bypass was found.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
require_cmd gh jq

repo="${OSS_PLATFORM_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
existing="$(gh api --paginate "repos/$repo/rulesets?includes_parents=false" | jq -s 'add // []')"
found=0

# shellcheck disable=SC2016 # a jq program
compare='
  def norm: walk(if type == "array" then sort else . end);
  def bypass: (. // []) | map({actor_id, actor_type, bypass_mode}) | sort_by(.actor_id);
  $f.name as $n
  | ( ("name", "target", "enforcement", "conditions") as $k
      | select(($f[$k] | norm) != ($g[$k] | norm))
      | "\($n): \($k): file=\($f[$k] | tojson) github=\($g[$k] | tojson)" ),
    ( select(($f.bypass_actors | bypass) != ($g.bypass_actors | bypass))
      | "\($n): bypass_actors: file=\($f.bypass_actors | bypass | tojson) github=\($g.bypass_actors | bypass | tojson)" ),
    ( $f.rules[] as $r
      | ([$g.rules[]? | select(.type == $r.type)] | first) as $gr
      | if $gr == null then "\($n): rules.\($r.type): file=present github=missing"
        else ( ($r.parameters // {}) | to_entries[]
               | select((.value | norm) != ($gr.parameters[.key] | norm))
               | "\($n): rules.\($r.type).parameters.\(.key): file=\(.value | tojson) github=\($gr.parameters[.key] | tojson)" )
        end ),
    ( $g.rules[]? | select(.type as $t | [$f.rules[].type] | index($t) | not)
      | "\($n): rules.\(.type): file=missing github=present" )'

for file in "$ROOT"/.github/rulesets/*.json; do
  name="$(jq -r .name "$file")"
  id="$(jq -r --arg name "$name" 'map(select(.name == $name)) | first | .id // empty' <<<"$existing")"
  if [[ -z "$id" ]]; then
    printf '%s: missing on GitHub (run just apply-rulesets)\n' "$name"
    found=1
    continue
  fi
  github="$(gh api "repos/$repo/rulesets/$id")"
  diffs="$(jq -nr --slurpfile f "$file" --argjson g "$github" "\$f[0] as \$f | $compare")"
  if [[ -n "$diffs" ]]; then
    printf '%s\n' "$diffs"
    found=1
  fi
done

bypasses="$(gh api --paginate "repos/$repo/rulesets/rule-suites?ref=refs/heads/main&rule_suite_result=bypass&time_period=week" |
  jq -rs 'add // [] | .[] | "bypass: \(.actor_name // "unknown") \(.pushed_at) \(.after_sha)"')"
if [[ -n "$bypasses" ]]; then
  printf '%s\n' "$bypasses"
  found=1
fi

if ((found == 0)); then
  log "no drift, and no bypass on main in the last week"
fi
((found == 0))
