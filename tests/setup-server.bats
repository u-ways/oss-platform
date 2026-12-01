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
  fake docker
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

@test "checks no prerequisites: docker is never called" {
  run "$CO/scripts/setup-server.sh"
  [ "$status" -eq 0 ]
  run ! grep -q '^docker' "$CALLS"
}

@test "fails when the installation fails" {
  FAKE_INSTALL_STATUS=1 run "$CO/scripts/setup-server.sh"
  [ "$status" -ne 0 ]
}
