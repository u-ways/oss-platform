#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/fetch.sh: verified downloads into the cache (file:// is
# the local file server), no second download, and a mismatch that leaves nothing behind.

load ../helpers
load fixture

setup() {
  pd_setup
  export XDG_CACHE_HOME="$BATS_TEST_TMPDIR/cache"
  SERVER="$BATS_TEST_TMPDIR/server/v1.2.3"
  mkdir -p "$SERVER"
  printf 'kind: List\n' >"$SERVER/install.yaml"
  printf 'kind: Dashboard\n' >"$SERVER/dashboard-install.yaml"
  cat >"$BATS_TEST_TMPDIR/versions.env" <<VERSIONS
ARGO_ROLLOUTS_VERSION=1.2.3
ARGO_ROLLOUTS_INSTALL_YAML_SHA256=$(sha256sum "$SERVER/install.yaml" | cut -d' ' -f1)
ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256=$(sha256sum "$SERVER/dashboard-install.yaml" | cut -d' ' -f1)
VERSIONS
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  export ARGO_ROLLOUTS_RELEASES_URL="file://$BATS_TEST_TMPDIR/server"
  CACHE="$XDG_CACHE_HOME/oss-platform/argo-rollouts/1.2.3"
}

@test "it downloads both files into the cache and prints the folder" {
  run --separate-stderr "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$CACHE" ]
  cmp "$SERVER/install.yaml" "$CACHE/install.yaml"
  cmp "$SERVER/dashboard-install.yaml" "$CACHE/dashboard-install.yaml"
  [[ "$stderr" == *"downloaded install.yaml"* ]]
}

@test "a second run downloads nothing" {
  run "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 0 ]
  rm -r "$BATS_TEST_TMPDIR/server"
  run --separate-stderr "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"cached install.yaml"* && "$stderr" == *"cached dashboard-install.yaml"* ]]
  [[ "$stderr" != *downloaded* ]]
}

@test "a wrong checksum names the file and both digests and leaves no file" {
  want="$(printf '0%.0s' {1..64})"
  sed -i "s/^ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256=.*/ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256=$want/" "$OSS_PLATFORM_VERSIONS_FILE"
  got="$(sha256sum "$SERVER/dashboard-install.yaml" | cut -d' ' -f1)"
  run "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"checksum mismatch for dashboard-install.yaml"* ]]
  [[ "$output" == *"expected $want, got $got"* ]]
  [ ! -e "$CACHE/dashboard-install.yaml" ]
  [ -z "$(find "$CACHE" -name '.dashboard-install.yaml.*')" ]
}

@test "a corrupted cache file is downloaded again" {
  run "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  printf 'tampered\n' >"$CACHE/install.yaml"
  run "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"downloading it again"* ]]
  cmp "$SERVER/install.yaml" "$CACHE/install.yaml"
}

@test "a failed download is named" {
  rm "$SERVER/install.yaml"
  run "$REPO_ROOT/scripts/progressive-delivery/fetch.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot download install.yaml for Argo Rollouts v1.2.3"* ]]
  [ ! -e "$CACHE/install.yaml" ]
}
