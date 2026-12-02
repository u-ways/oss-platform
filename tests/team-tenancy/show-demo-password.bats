#!/usr/bin/env bats
# Tests for scripts/team-tenancy/show-demo-password.sh against a fake kubectl (task 6.4): one demo
# user's password is printed on request, by username or Secret key, and an unknown user is refused.
# covers: scripts/team-tenancy/show-demo-password.sh

load ../helpers
load fixture

setup() {
  tt_setup
  tt_fake_kubectl '
case "$*" in
  *"get secret team-demo-users -o go-template"*) printf "%s" "c2VjcmV0LXZhbHVl" ;;
esac
exit 0'
}

@test "show-demo-password prints one value by key or username" {
  run scripts/team-tenancy/show-demo-password.sh payments-dev
  [ "$status" -eq 0 ]
  [ "$output" = "secret-value" ]
  run scripts/team-tenancy/show-demo-password.sh payments-dev@example.org
  [ "$output" = "secret-value" ]
}

@test "an unknown demo user is refused" {
  run scripts/team-tenancy/show-demo-password.sh nobody
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown demo user"* ]]
}
