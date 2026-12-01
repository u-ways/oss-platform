#!/usr/bin/env bats
# Tests for scripts/setup-server.sh, run from a scratch checkout with a fake installer.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib"
  cp "$REPO_ROOT/scripts/setup-server.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  printf 'TOOLS_SERVER="just"\nJUST_VERSION=9.9.9\n' >"$CO/versions.env"
  cat >"$CO/scripts/install-tools.sh" <<'FAKE'
#!/usr/bin/env bash
{ printf 'install-tools'; printf ' %s' "$@"; printf '\n'; } >>"$CALLS"
[[ "${FAKE_INSTALL_STATUS:-0}" == 0 ]] || exit "$FAKE_INSTALL_STATUS"
printf 'just 9.9.9 installed\n'
FAKE
  chmod +x "$CO/scripts/install-tools.sh"
  mkdir -p "$CO/scripts/foundation"
  cat >"$CO/scripts/foundation/verify-host.sh" <<'FAKE'
#!/usr/bin/env bash
{ printf 'verify-host\n'; } >>"$CALLS"
if [[ "${FAKE_VERIFY_HOST_STATUS:-0}" == 0 ]]; then
  printf 'PASS docker\nPASS ports\n2 passed, 0 failed\n'
else
  printf 'PASS docker\nFAIL ports: port 3000 is taken by container grafana-old\n1 passed, 1 failed\n'
  exit "$FAKE_VERIFY_HOST_STATUS"
fi
FAKE
  chmod +x "$CO/scripts/foundation/verify-host.sh"
  fake hostname
}

@test "installs TOOLS_SERVER with links in ~/.local/bin" {
  run "$CO/scripts/setup-server.sh"
  [ "$status" -eq 0 ]
  grep -qx 'install-tools --link-user-bin server' "$CALLS"
}

@test "reports the host and the tool table" {
  FAKE_HOSTNAME=u-server run "$CO/scripts/setup-server.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"host     u-server"* ]]
  [[ "$output" == *"kernel   "* ]]
  [[ "$output" == *"cpus     "* ]]
  [[ "$output" == *"memory   "*"GiB"* ]]
  [[ "$output" == *"Tools (TOOLS_SERVER, linked into ~/.local/bin)"* ]]
  [[ "$output" == *"  just 9.9.9 installed"* ]]
}

@test "ends with the verify-host table after the tools" {
  run "$CO/scripts/setup-server.sh"
  [ "$status" -eq 0 ]
  [ "$(tail -n1 "$CALLS")" = "verify-host" ]
  [[ "$output" == *"  just 9.9.9 installed"*"Host checks (just verify-host)"*"  PASS docker"*"  PASS ports"* ]]
}

@test "a failing host check is shown with the fix and leaves the exit status at 0" {
  FAKE_VERIFY_HOST_STATUS=1 run "$CO/scripts/setup-server.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'  FAIL ports: port 3000 is taken by container grafana-old (fix it, then run `just verify-host`)'* ]]
  [[ "$output" == *'a host check failed: fix it, then run `just verify-host`'* ]]
}

@test "fails when the installation fails" {
  FAKE_INSTALL_STATUS=1 run "$CO/scripts/setup-server.sh"
  [ "$status" -ne 0 ]
}
