#!/usr/bin/env bats
# The local writer must never run against the disposable server checkout.

load ../helpers

setup() {
  common_setup
}

@test "serve-teams refuses a server even with explicit lab arguments" {
  export OSS_PLATFORM_ON_SERVER=1
  run just serve-teams --lab example
  [ "$status" -eq 1 ]
  [[ "$output" == *"on the workstation"* ]]
  [ ! -e "$HOME/.local/state/oss-platform/teams" ]
}

@test "serve-teams documents explicit opt-in and rejects unknown options" {
  run just serve-teams --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--lab CLUSTER_UID"* ]]
  run just serve-teams --apply
  [ "$status" -ne 0 ]
  [[ "$output" == *"unrecognized arguments"* ]]
}
