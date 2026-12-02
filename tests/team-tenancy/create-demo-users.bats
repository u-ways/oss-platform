#!/usr/bin/env bats
# Tests for scripts/team-tenancy/create-demo-users.sh against fake kubectl and python3 (task 6.4):
# the Secret is ensured with a generated value per demo user and never printed, and the users go
# to the ThunderID helper on stdin.
# covers: scripts/team-tenancy/create-demo-users.sh

load ../helpers
load fixture

setup() {
  tt_setup
  fake python3 'cat >"$BATS_TEST_TMPDIR/users.json"; echo "created payments-dev@example.org"'
  tt_fake_kubectl '
case "$*" in
  *"get secret team-demo-users"*) exit 1 ;;
  *"get namespace oss-platform-teams"*) exit 0 ;;
esac
exit 0'
}

@test "the Secret gets one generated key per demo user and no password is printed" {
  run scripts/team-tenancy/create-demo-users.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"created oss-platform-teams/team-demo-users"* ]]
  [[ "$output" == *"created payments-dev@example.org"* ]]
  secret="$(sed '/^---$/,$d' "$KUBECTL_STDIN_LOG")"
  for key in platform-dev payments-dev catalogue-dev; do
    value="$(printf '%s\n' "$secret" | sed -n "s/^  \"$key\": \"\\(.*\\)\"\$/\\1/p")"
    [ "${#value}" -eq 32 ]
    [[ "$output" != *"$value"* ]]
  done
  jq -e '.users | length == 3' "$BATS_TEST_TMPDIR/users.json" >/dev/null
  grep -q 'idp_admin.py create-demo-users' "$CALLS"
}
