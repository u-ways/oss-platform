#!/usr/bin/env bats
# Tests for scripts/openchoreo/login-occ.sh: the pinned occ alone is installed, the tunnel is
# checked before anything else, and occ is pointed at the API before the PKCE sign-in.

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/openchoreo"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/delegate.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/openchoreo/login-occ.sh" "$COPY/scripts/openchoreo/"
  printf '#!/usr/bin/env bash\necho "install-tools $*" >>"%s"\n' "$CALLS" >"$COPY/scripts/install-tools.sh"
  chmod +x "$COPY/scripts/install-tools.sh"
  fake hostname
  fake curl 'exit "${FAKE_CURL_STATUS:-0}"'
  fake occ
}

@test "installs occ alone, checks the API through the tunnel, points occ at it and signs in" {
  run "$COPY/scripts/openchoreo/login-occ.sh"
  [ "$status" -eq 0 ]
  [ "$(grep '^install-tools' "$CALLS")" = "install-tools --quiet --link-user-bin occ" ]
  grep -q 'curl .*http://api.openchoreo.localhost:8180/health' "$CALLS"
  [ "$(grep '^occ' "$CALLS")" = "$(printf 'occ config controlplane update default --url http://api.openchoreo.localhost:8180\nocc login')" ]
}

@test "a closed tunnel stops with the open-portal hint before occ login starts" {
  export FAKE_CURL_STATUS=7
  run "$COPY/scripts/openchoreo/login-occ.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just open-portal` in another terminal first'* ]]
  run ! grep -q '^occ' "$CALLS"
  grep -q '^install-tools --quiet --link-user-bin occ$' "$CALLS"
}

@test "refuses to run where the platform lives" {
  export FAKE_HOSTNAME=u-server
  run "$COPY/scripts/openchoreo/login-occ.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just login-occ` on the workstation'* ]]
  [ ! -s "$CALLS" ] || run ! grep -qE '^(occ|install-tools)' "$CALLS"
}
