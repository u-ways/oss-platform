#!/usr/bin/env bats
# Tests for scripts/team-tenancy/seed-teams.sh (task 6.5): install, demo users, then publishing,
# stopping at the first failure. The steps are stubs in a copy of the tree.
# covers: scripts/team-tenancy/seed-teams.sh

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/team-tenancy"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/team-tenancy/seed-teams.sh" "$COPY/scripts/team-tenancy/"
  for step in install-team-tenancy create-demo-users apply-teams; do
    printf '#!/usr/bin/env bash\necho %s >>"%s"\nexit "${FAIL_%s:-0}"\n' "$step" "$CALLS" "${step//-/_}" >"$COPY/scripts/team-tenancy/$step.sh"
    chmod +x "$COPY/scripts/team-tenancy/$step.sh"
  done
}

@test "install, demo users, then publishing" {
  run "$COPY/scripts/team-tenancy/seed-teams.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'install-team-tenancy\ncreate-demo-users\napply-teams')" ]
}

@test "a failing install stops before publishing" {
  export FAIL_install_team_tenancy=3
  run "$COPY/scripts/team-tenancy/seed-teams.sh"
  [ "$status" -eq 3 ]
  [ "$(cat "$CALLS")" = "install-team-tenancy" ]
}
