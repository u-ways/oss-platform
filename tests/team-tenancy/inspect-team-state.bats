#!/usr/bin/env bats
# covers: scripts/team-tenancy/inspect-team-state.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_fake_kubectl 'exit 0'
}

@test "inspection refuses another context without reading team data" {
  fake kubectl 'echo wrong-context'
  run scripts/team-tenancy/inspect-team-state.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"not k3d-oss-platform"* ]]
  run ! grep -q 'teams-source' "$CALLS"
}

@test "missing published source returns an error instead of an empty list" {
  run scripts/team-tenancy/inspect-team-state.sh
  [ "$status" -eq 1 ]
  jq -e '.error | contains("source-unavailable")' <<<"$output"
  run ! grep -Eq 'kubectl (replace|patch|apply)' "$CALLS"
}
