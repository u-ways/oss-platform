#!/usr/bin/env bats
# covers: scripts/team-tenancy/publish-team-lab.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_fake_kubectl 'exit 0'
}

@test "lab publication refuses a missing server lock even if a flag is set" {
  export OSS_PLATFORM_LOCKED=1
  run scripts/team-tenancy/publish-team-lab.sh create target uid 1 before after - session 123
  [ "$status" -eq 1 ]
  jq -e '.unpublished == true and (.error | contains("server lock"))' <<<"$output"
  run ! grep -Eq 'kubectl (replace|patch|apply)' "$CALLS"
}

@test "server delegation holds the same lock while rechecking the lab target and publishing" {
  export OSS_PLATFORM_SERVER=local
  fake python3 '
    [[ "$OSS_PLATFORM_LOCKED" == 1 && /dev/fd/9 -ef "$HOME/.local/state/oss-platform/server.lock" ]] || exit 1
    flock -n "$HOME/.local/state/oss-platform/server.lock" true && exit 2
    echo "$@"'
  run just publish-team-lab delete target uid 2 before after identity session 123
  [ "$status" -eq 0 ]
  [[ "$output" == *"publish_team_lab.py delete target uid 2 before after identity session 123" ]]
  grep -q 'get nodes -o name' "$CALLS"
}
