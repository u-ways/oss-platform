# shellcheck shell=bash
# Loaded by every test file (load helpers, or load ../helpers from a sub-folder), whose
# setup() calls common_setup. It isolates the test from the contributor's machine and
# provides fakes:
#
#   REPO_ROOT              this checkout
#   common_setup           HOME, XDG dirs, tool store, server name and git identity under
#                          $BATS_TEST_TMPDIR; personal settings unset; $BATS_TEST_TMPDIR/bin
#                          first on PATH
#   fake <cmd> [body]      install a fake command for this test. It appends "<cmd> <args…>"
#                          to $CALLS and then runs body (bash), or the default behaviour
#                          below, which FAKE_* variables steer
#   calls                  print $CALLS (empty when nothing was called)
#   make_repo <dir>        a git repository with one commit, using the test identity
#
# Fixture files never end in .bats, so bats --recursive never runs them.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export REPO_ROOT

common_setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  export OSS_PLATFORM_HOME="$BATS_TEST_TMPDIR/store"
  export OSS_PLATFORM_SERVER=u-server
  export CALLS="$BATS_TEST_TMPDIR/calls.log"
  mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_RUNTIME_DIR" "$BATS_TEST_TMPDIR/bin"
  unset CI GITHUB_ACTIONS GITHUB_PATH GITHUB_SHA GH_TOKEN GH_REPO XDG_DATA_HOME \
    OSS_PLATFORM_ON_SERVER OSS_PLATFORM_LOCKED OSS_PLATFORM_VERSIONS_FILE \
    OSS_PLATFORM_REMOTE_DIR OSS_PLATFORM_REPO OSS_PLATFORM_LOCK_WAIT
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  # git behaves the same on a workstation that signs commits and on a bare runner
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.invalid"
  export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.invalid"
}

calls() {
  if [[ -f "$CALLS" ]]; then cat "$CALLS"; fi
}

make_repo() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init --quiet --initial-branch=main
  if [[ -z "$(find "$dir" -mindepth 1 -maxdepth 1 ! -name .git -print -quit)" ]]; then
    printf 'fixture\n' >"$dir/README.md"
  fi
  git -C "$dir" add -A
  git -C "$dir" commit --quiet -m "chore: fixture"
}

# The fakes' bodies are bash source, so their $ expressions stay unexpanded on purpose.
# shellcheck disable=SC2016
_fake_default() {
  case "$1" in
    hostname) printf 'printf "%%s\\n" "${FAKE_HOSTNAME:-workstation}"\n' ;;
    uname)
      cat <<'EOF'
case "${1:-}" in
  -s) printf '%s\n' "${FAKE_UNAME_S:-Linux}" ;;
  -m) printf '%s\n' "${FAKE_UNAME_M:-x86_64}" ;;
  *) printf '%s\n' "${FAKE_UNAME_S:-Linux}" ;;
esac
EOF
      ;;
    ssh)
      cat <<'EOF'
for a in "$@"; do
  if [[ "$a" == -n ]]; then exit "${FAKE_SSH_PREFLIGHT_STATUS:-0}"; fi
done
if [[ -n "${FAKE_SSH_OUTPUT:-}" ]]; then printf '%s\n' "$FAKE_SSH_OUTPUT"; fi
exit "${FAKE_SSH_STATUS:-0}"
EOF
      ;;
    rsync) printf 'exit "${FAKE_RSYNC_STATUS:-0}"\n' ;;
    curl)
      cat <<'EOF'
out=""
while (($#)); do
  if [[ "$1" == -o ]]; then out=$2; shift; fi
  shift
done
[[ "${FAKE_CURL_STATUS:-0}" == 0 ]] || exit "$FAKE_CURL_STATUS"
cp "$FAKE_CURL_FILE" "$out"
EOF
      ;;
    git)
      cat <<'EOF'
if [[ "${1:-}" == -c ]]; then shift 2; fi
case "${1:-}" in
  clone)
    dest="${*: -1}"
    mkdir -p "$dest/.git"
    cp -R "$FAKE_GIT_TREE/." "$dest/"
    ;;
  -C)
    if [[ "${3:-}" == rev-parse ]]; then printf '%s\n' "$FAKE_GIT_COMMIT"; fi
    ;;
esac
EOF
      ;;
    drawio)
      cat <<'EOF'
out=""
while (($#)); do
  if [[ "$1" == --output ]]; then out=$2; shift; fi
  shift
done
[[ -z "$out" ]] || printf 'png\n' >"$out"
exit "${FAKE_DRAWIO_STATUS:-0}"
EOF
      ;;
    *) printf 'exit 0\n' ;;
  esac
}

fake() {
  local cmd=$1 body=${2:-}
  [[ -n "$body" ]] || body="$(_fake_default "$cmd")"
  {
    printf '#!/usr/bin/env bash\n'
    # shellcheck disable=SC2016 # the fake expands "$@" and $CALLS when it runs
    printf '{ printf "%%s" %q; printf " %%s" "$@"; printf "\\n"; } >>"$CALLS"\n' "$cmd"
    printf '%s\n' "$body"
  } >"$BATS_TEST_TMPDIR/bin/$cmd"
  chmod +x "$BATS_TEST_TMPDIR/bin/$cmd"
}
