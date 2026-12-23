#!/usr/bin/env bats
# Tests for scripts/install-tools.sh. The script runs from a copy in a scratch checkout, so
# its links land there, and every download comes from a fake curl or git.

load helpers

setup() {
  common_setup
  CHECKOUT="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CHECKOUT/scripts/lib"
  cp "$REPO_ROOT/scripts/install-tools.sh" "$CHECKOUT/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CHECKOUT/scripts/lib/"

  # a just release archive and its checksum
  mkdir -p "$BATS_TEST_TMPDIR/pkg"
  printf '#!/usr/bin/env bash\necho "just 9.9.9"\n' >"$BATS_TEST_TMPDIR/pkg/just"
  chmod +x "$BATS_TEST_TMPDIR/pkg/just"
  tar -czf "$BATS_TEST_TMPDIR/just.tar.gz" -C "$BATS_TEST_TMPDIR/pkg" just
  JUST_SUM="$(sha256sum "$BATS_TEST_TMPDIR/just.tar.gz" | cut -d' ' -f1)"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/just.tar.gz"

  # a bats source tree for the fake git clone
  mkdir -p "$BATS_TEST_TMPDIR/bats-tree/bin"
  printf '#!/usr/bin/env bash\necho "Bats 9.9.9"\n' >"$BATS_TEST_TMPDIR/bats-tree/bin/bats"
  chmod +x "$BATS_TEST_TMPDIR/bats-tree/bin/bats"
  export FAKE_GIT_TREE="$BATS_TEST_TMPDIR/bats-tree"
  export FAKE_GIT_COMMIT=1111111111111111111111111111111111111111

  write_versions "$JUST_SUM"
  fake curl
  fake git
  fake uname
}

write_versions() {
  cat >"$CHECKOUT/versions.env" <<VERSIONS
TOOLS_CHECK="just bats"
TOOLS_SERVER="just"
JUST_VERSION=9.9.9
JUST_SHA256_LINUX_AMD64=$1
BATS_VERSION=v9.9.9
BATS_COMMIT=${2:-1111111111111111111111111111111111111111}
VERSIONS
}

install() {
  "$CHECKOUT/scripts/install-tools.sh" "$@"
}

@test "a matching checksum installs into the store and links into the checkout" {
  run install just
  [ "$status" -eq 0 ]
  [ "$output" = "just 9.9.9 installed" ]
  [ -f "$OSS_PLATFORM_HOME/tools/just/9.9.9/.pin" ]
  [ "$(cat "$OSS_PLATFORM_HOME/tools/just/9.9.9/.pin")" = "$JUST_SUM" ]
  [ "$(readlink "$CHECKOUT/.tools/bin/just")" = "$OSS_PLATFORM_HOME/tools/just/9.9.9/just" ]
  run "$CHECKOUT/.tools/bin/just"
  [ "$output" = "just 9.9.9" ]
  grep -q 'curl .*https://github.com/casey/just/releases/download/9.9.9/just-9.9.9-x86_64-unknown-linux-musl.tar.gz' "$CALLS"
  [ ! -e "$HOME/.local/bin/just" ]
}

@test "a group name installs every tool in the group" {
  run install check
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "just 9.9.9 installed" ]
  [ "${lines[1]}" = "bats 9.9.9 installed" ]
  [ -L "$CHECKOUT/.tools/bin/bats" ]
  [ ! -e "$OSS_PLATFORM_HOME/tools/bats/9.9.9/.git" ]
  grep -q 'clone --quiet --depth 1 --branch v9.9.9 https://github.com/bats-core/bats-core.git' "$CALLS"
}

@test "the portal installer links Node and its bundled npm from the same verified archive" {
  pkg="$BATS_TEST_TMPDIR/pkg/node-v9.9.9-linux-x64"
  mkdir -p "$pkg/bin" "$pkg/lib/node_modules/npm/bin"
  touch "$pkg/bin/node" "$pkg/lib/node_modules/npm/bin/npm-cli.js"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/node.tar.xz"
  tar -cJf "$FAKE_CURL_FILE" -C "$BATS_TEST_TMPDIR/pkg" node-v9.9.9-linux-x64
  printf 'NODE_VERSION=9.9.9\nNODE_SHA256_LINUX_AMD64=%s\n' \
    "$(sha256sum "$FAKE_CURL_FILE" | cut -d' ' -f1)" >>"$CHECKOUT/versions.env"
  install node
  grep -q 'nodejs.org/dist/v9.9.9/node-v9.9.9-linux-x64.tar.xz' "$CALLS"
  [ -x "$CHECKOUT/.tools/bin/node" ]
  [ -x "$CHECKOUT/.tools/bin/npm" ]
  [ ! -e "$HOME/.local/bin/npm" ]
}

@test "the portal browser uses the arm64 archive and makes the verified zip entry executable" {
  export FAKE_UNAME_M=aarch64 FAKE_CURL_FILE="$BATS_TEST_TMPDIR/browser.zip"
  mkdir -p "$BATS_TEST_TMPDIR/chrome-linux"
  touch "$BATS_TEST_TMPDIR/chrome-linux/headless_shell"
  python3 -m zipfile -c "$FAKE_CURL_FILE" "$BATS_TEST_TMPDIR/chrome-linux"
  printf 'CHROMIUM_HEADLESS_SHELL_VERSION=99\nCHROMIUM_HEADLESS_SHELL_SHA256_LINUX_ARM64=%s\n' \
    "$(sha256sum "$FAKE_CURL_FILE" | cut -d' ' -f1)" >>"$CHECKOUT/versions.env"
  install chromium-headless-shell
  grep -q 'chromium/99/chromium-headless-shell-linux-arm64.zip' "$CALLS"
  [ -x "$CHECKOUT/.tools/bin/chromium-headless-shell" ]
  [ ! -e "$HOME/.local/bin/chromium-headless-shell" ]
}

@test "a checksum mismatch names both values and leaves nothing behind" {
  write_versions "$(printf '0%.0s' {1..64})"
  run install just
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch for just 9.9.9: expected $(printf '0%.0s' {1..64}), got $JUST_SUM"* ]]
  [ ! -e "$OSS_PLATFORM_HOME/tools/just" ] || [ -z "$(ls -A "$OSS_PLATFORM_HOME/tools/just")" ]
  [ -z "$(ls -A "$OSS_PLATFORM_HOME/tmp")" ]
  [ ! -e "$CHECKOUT/.tools/bin/just" ]
}

@test "a git commit mismatch names both commits and leaves nothing behind" {
  write_versions "$JUST_SUM" 2222222222222222222222222222222222222222
  run install bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"commit mismatch for bats 9.9.9: expected 2222222222222222222222222222222222222222, got 1111111111111111111111111111111111111111"* ]]
  [ ! -e "$OSS_PLATFORM_HOME/tools/bats/9.9.9" ]
  [ -z "$(ls -A "$OSS_PLATFORM_HOME/tmp")" ]
  [ ! -e "$CHECKOUT/.tools/bin/bats" ]
}

@test "a second run downloads nothing and re-creates a removed link" {
  install just
  rm "$CHECKOUT/.tools/bin/just"
  : >"$CALLS"
  run install just
  [ "$status" -eq 0 ]
  [ "$output" = "just 9.9.9 up to date" ]
  run ! grep -q '^curl' "$CALLS"
  [ -L "$CHECKOUT/.tools/bin/just" ]
}

@test "an arm64 machine without an arm64 checksum names the missing key" {
  export FAKE_UNAME_M=aarch64
  run install just
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing JUST_SHA256_LINUX_ARM64 (or JUST_SHA256_ANY) in versions.env"* ]]
}

@test "an unknown machine type fails clearly" {
  export FAKE_UNAME_M=riscv64
  run install just
  [ "$status" -eq 1 ]
  [[ "$output" == *"unsupported machine type riscv64"* ]]
}

@test "a non-Linux system fails clearly" {
  export FAKE_UNAME_S=Darwin
  run install just
  [ "$status" -eq 1 ]
  [[ "$output" == *"unsupported operating system Darwin"* ]]
}

@test "a missing version key is named" {
  printf 'TOOLS_CHECK="just"\n' >"$CHECKOUT/versions.env"
  run install check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing JUST_VERSION"* ]]
}

@test "an unknown tool is rejected" {
  run install nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown tool or group 'nonesuch'"* ]]
}

@test "a shared version key is followed" {
  sed -i 's/^JUST_VERSION=.*/JUST_VERSION_KEY=SHARED_VERSION\nSHARED_VERSION=9.9.9/' "$CHECKOUT/versions.env"
  run install just
  [ "$status" -eq 0 ]
  [ "$output" = "just 9.9.9 installed" ]
}

@test "--link-user-bin links into ~/.local/bin but keeps a foreign file" {
  mkdir -p "$HOME/.local/bin"
  printf 'mine\n' >"$HOME/.local/bin/just"
  run install --link-user-bin server
  [ "$status" -eq 0 ]
  [ "$output" = "just 9.9.9 installed; kept ~/.local/bin/just" ]
  [ "$(cat "$HOME/.local/bin/just")" = "mine" ]

  rm "$HOME/.local/bin/just"
  run install --link-user-bin server
  [ "$output" = "just 9.9.9 up to date" ]
  [ "$(readlink "$HOME/.local/bin/just")" = "$OSS_PLATFORM_HOME/tools/just/9.9.9/just" ]
}

@test "--link-user-bin replaces its own earlier link" {
  mkdir -p "$HOME/.local/bin" "$OSS_PLATFORM_HOME/tools/just/0.0.1"
  ln -s "$OSS_PLATFORM_HOME/tools/just/0.0.1/just" "$HOME/.local/bin/just"
  run install --link-user-bin just
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.local/bin/just")" = "$OSS_PLATFORM_HOME/tools/just/9.9.9/just" ]
}

@test "GITHUB_PATH gets the checkout's .tools/bin once" {
  export GITHUB_PATH="$BATS_TEST_TMPDIR/github_path"
  install --quiet just
  install --quiet just
  [ "$(cat "$GITHUB_PATH")" = "$CHECKOUT/.tools/bin" ]
}

@test "--quiet prints nothing and --list prints the table" {
  run install --quiet just
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run install --list
  [ "$output" = "$(printf 'just\nshellcheck\nactionlint\nyq\nopenspec\nuv\nbats\nk3d\nkubectl\nhelm\nkubectl-argo-rollouts\ngator\nocc\npromtool\nkustomize\nnode\nchromium-headless-shell\nnats-server')" ]
}

@test "a store directory without a matching stamp is named, not nested" {
  mkdir -p "$OSS_PLATFORM_HOME/tools/just/9.9.9"
  printf 'partial\n' >"$OSS_PLATFORM_HOME/tools/just/9.9.9/leftover"
  run install just
  [ "$status" -eq 1 ]
  [[ "$output" == *"$OSS_PLATFORM_HOME/tools/just/9.9.9 already exists without a matching .pin stamp"* ]]
  [ ! -e "$OSS_PLATFORM_HOME/tools/just/9.9.9/tree" ]
}

@test "two installs in parallel leave exactly one complete store directory" {
  fake curl 'out=""; while (($#)); do if [[ "$1" == -o ]]; then out=$2; shift; fi; shift; done; sleep 1; cp "$FAKE_CURL_FILE" "$out"'
  mkdir -p "$BATS_TEST_TMPDIR/second/scripts/lib"
  cp -R "$CHECKOUT/scripts" "$BATS_TEST_TMPDIR/second/"
  cp "$CHECKOUT/versions.env" "$BATS_TEST_TMPDIR/second/"
  install --quiet just &
  first=$!
  "$BATS_TEST_TMPDIR/second/scripts/install-tools.sh" --quiet just
  wait "$first"
  [ "$(grep -c '^curl' "$CALLS")" -eq 1 ]
  [ "$(ls "$OSS_PLATFORM_HOME/tools/just")" = "9.9.9" ]
  [ "$(find "$OSS_PLATFORM_HOME/tools/just/9.9.9" -mindepth 1 -printf '%P\n' | LC_ALL=C sort)" = $'.pin\njust' ]
  [ -L "$CHECKOUT/.tools/bin/just" ]
  [ -L "$BATS_TEST_TMPDIR/second/.tools/bin/just" ]
}

# archive <name> <mode> <member path>: a tar.gz holding one fake command at <member path>,
# recorded with <mode>; prints its SHA-256
archive() {
  local name=$1 mode=$2 member=$3 dir="$BATS_TEST_TMPDIR/pkg-$1"
  mkdir -p "$dir/$(dirname "$member")"
  printf '#!/usr/bin/env bash\necho "%s fake"\n' "$name" >"$dir/$member"
  chmod "$mode" "$dir/$member"
  tar -czf "$BATS_TEST_TMPDIR/$name.tar.gz" -C "$dir" "$member"
  sha256sum "$BATS_TEST_TMPDIR/$name.tar.gz" | cut -d' ' -f1
}

@test "a shared version key installs that version into the tool's store path" {
  sum="$(archive gator 0755 gator)"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/gator.tar.gz"
  cat >"$CHECKOUT/versions.env" <<VERSIONS
TOOLS_SERVER="gator"
GATEKEEPER_VERSION=3.23.1
GATOR_VERSION_KEY=GATEKEEPER_VERSION
GATOR_SHA256_LINUX_AMD64=$sum
VERSIONS
  run install server
  [ "$status" -eq 0 ]
  [ "$output" = "gator 3.23.1 installed" ]
  [ -x "$OSS_PLATFORM_HOME/tools/gator/3.23.1/gator" ]
  grep -q 'curl .*https://github.com/open-policy-agent/gatekeeper/releases/download/v3.23.1/gator-v3.23.1-linux-amd64.tar.gz' "$CALLS"
}

@test "kubectl-argo-rollouts looks up KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64" {
  printf '#!/usr/bin/env bash\necho rollouts\n' >"$BATS_TEST_TMPDIR/rollouts"
  sum="$(sha256sum "$BATS_TEST_TMPDIR/rollouts" | cut -d' ' -f1)"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/rollouts"
  printf 'ARGO_ROLLOUTS_VERSION=1.10.2\nKUBECTL_ARGO_ROLLOUTS_VERSION_KEY=ARGO_ROLLOUTS_VERSION\n' >"$CHECKOUT/versions.env"
  run install kubectl-argo-rollouts
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64 (or KUBECTL_ARGO_ROLLOUTS_SHA256_ANY) in versions.env"* ]]

  printf 'KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64=%s\n' "$sum" >>"$CHECKOUT/versions.env"
  run install kubectl-argo-rollouts
  [ "$status" -eq 0 ]
  [ "$output" = "kubectl-argo-rollouts 1.10.2 installed" ]
  [ "$(stat -c %a "$OSS_PLATFORM_HOME/tools/kubectl-argo-rollouts/1.10.2/kubectl-argo-rollouts")" = 755 ]
  grep -q 'curl .*argo-rollouts/releases/download/v1.10.2/kubectl-argo-rollouts-linux-amd64' "$CALLS"
}

@test "a member archived with mode 0777 is installed with mode 0755" {
  sum="$(archive occ 0777 occ)"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/occ.tar.gz"
  printf 'OPENCHOREO_VERSION=1.3.3\nOCC_VERSION_KEY=OPENCHOREO_VERSION\nOCC_SHA256_LINUX_AMD64=%s\n' "$sum" >"$CHECKOUT/versions.env"
  [ "$(tar -tvzf "$FAKE_CURL_FILE" | cut -c1-10)" = "-rwxrwxrwx" ]
  run install occ
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$OSS_PLATFORM_HOME/tools/occ/1.3.3/occ")" = 755 ]
  run "$CHECKOUT/.tools/bin/occ"
  [ "$output" = "occ fake" ]
}

@test "a member archived without the execute bit is installed with mode 0755" {
  sum="$(archive helm 0644 linux-amd64/helm)"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/helm.tar.gz"
  printf 'HELM_VERSION=4.3.2\nHELM_SHA256_LINUX_AMD64=%s\n' "$sum" >"$CHECKOUT/versions.env"
  run install helm
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$OSS_PLATFORM_HOME/tools/helm/4.3.2/linux-amd64/helm")" = 755 ]
  [ "$(readlink "$CHECKOUT/.tools/bin/helm")" = "$OSS_PLATFORM_HOME/tools/helm/4.3.2/linux-amd64/helm" ]
}

@test "--print-keys resolves the three shared versions and downloads nothing" {
  cat >"$CHECKOUT/versions.env" <<'VERSIONS'
TOOLS_SERVER="just kubectl-argo-rollouts gator occ"
JUST_VERSION=9.9.9
ARGO_ROLLOUTS_VERSION=1.10.2
KUBECTL_ARGO_ROLLOUTS_VERSION_KEY=ARGO_ROLLOUTS_VERSION
GATEKEEPER_VERSION=3.23.1
GATOR_VERSION_KEY=GATEKEEPER_VERSION
OPENCHOREO_VERSION=1.3.3
OCC_VERSION_KEY=OPENCHOREO_VERSION
VERSIONS
  run install --print-keys server bats
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "just JUST_VERSION JUST_SHA256_LINUX_AMD64" ]
  [ "${lines[1]}" = "kubectl-argo-rollouts ARGO_ROLLOUTS_VERSION KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64" ]
  [ "${lines[2]}" = "gator GATEKEEPER_VERSION GATOR_SHA256_LINUX_AMD64" ]
  [ "${lines[3]}" = "occ OPENCHOREO_VERSION OCC_SHA256_LINUX_AMD64" ]
  [ "${lines[4]}" = "bats BATS_VERSION BATS_COMMIT" ]
  [ "${#lines[@]}" -eq 5 ]
  run ! grep -qE '^(curl|git) ' "$CALLS"
  [ ! -e "$OSS_PLATFORM_HOME" ]
}

@test "--print-keys names the ANY checksum key when only that one is set" {
  printf 'JUST_VERSION=9.9.9\nJUST_SHA256_ANY=%s\n' "$JUST_SUM" >"$CHECKOUT/versions.env"
  run install --print-keys just
  [ "$status" -eq 0 ]
  [ "$output" = "just JUST_VERSION JUST_SHA256_ANY" ]
}

@test "NATS uses a checked release archive for the current architecture" {
  mkdir -p "$BATS_TEST_TMPDIR/nats-server-v9.9.9-linux-amd64"
  touch "$BATS_TEST_TMPDIR/nats-server-v9.9.9-linux-amd64/nats-server"
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/nats.tar.gz"
  tar -czf "$FAKE_CURL_FILE" -C "$BATS_TEST_TMPDIR" nats-server-v9.9.9-linux-amd64
  printf 'NATS_SERVER_VERSION=9.9.9\nNATS_SERVER_SHA256_LINUX_AMD64=%s\n' \
    "$(sha256sum "$FAKE_CURL_FILE" | cut -d' ' -f1)" >>"$CHECKOUT/versions.env"
  install nats-server
  grep -q 'nats-io/nats-server/releases/download/v9.9.9/nats-server-v9.9.9-linux-amd64.tar.gz' "$CALLS"
  [ -x "$CHECKOUT/.tools/bin/nats-server" ]
}
