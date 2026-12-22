load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{lib,portal} .tools/{bin,portal-source}
  cp "$REPO_ROOT/scripts/lib/"{common,delegate}.sh scripts/lib/
  cp "$REPO_ROOT/scripts/portal/build-portal.sh" scripts/portal/
  cp "$REPO_ROOT/versions.env" .
  ln -s "$REPO_ROOT/.tools/bin/node" .tools/bin/node
  fake curl
}

@test "the portal build only runs on a workstation" {
  export OSS_PLATFORM_SERVER=local
  run scripts/portal/build-portal.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'on the workstation'* ]]
  [ -z "$(calls)" ]
}

@test "an offline build without source fails before Yarn or a network request" {
  run scripts/portal/build-portal.sh --offline
  [ "$status" -ne 0 ]
  [[ "$output" == *'just build-portal --prepare'* ]]
  [ -z "$(calls)" ]
}

@test "a changed cached archive fails verification before extraction" {
  commit="$(sed -n 's/^PORTAL_SOURCE_COMMIT=//p' versions.env)"
  echo wrong >".tools/portal-source/$commit.tar.gz"
  run scripts/portal/build-portal.sh --offline
  [ "$status" -ne 0 ]
  [[ "$output" == *'checksum mismatch'* ]]
  [ -z "$(calls)" ]
}

@test "a changed upstream lock or Yarn binary fails independently of the archive check" {
  mkdir -p upstream/.yarn/releases
  yarn_version="$(sed -n 's/^PORTAL_YARN_VERSION=//p' versions.env)"
  yarn="upstream/.yarn/releases/yarn-$yarn_version.cjs"
  echo 'throw new Error("must not execute")' >"$yarn"
  touch upstream/yarn.lock
  export FAKE_CURL_FILE="$BATS_TEST_TMPDIR/example.tar.gz"
  tar -czf "$FAKE_CURL_FILE" upstream
  sum="$(sha256sum "$FAKE_CURL_FILE" | cut -d' ' -f1)"
  sed -i "s/^PORTAL_SOURCE_SHA256_ANY=.*/PORTAL_SOURCE_SHA256_ANY=$sum/" versions.env
  run scripts/portal/build-portal.sh --prepare
  [ "$status" -ne 0 ]
  [[ "$output" == *'checksum mismatch for yarn-'* ]]
  sum="$(sha256sum "$yarn" | cut -d' ' -f1)"
  sed -i "s/^PORTAL_YARN_SHA256_ANY=.*/PORTAL_YARN_SHA256_ANY=$sum/" versions.env
  run scripts/portal/build-portal.sh --offline
  [ "$status" -ne 0 ]
  [[ "$output" == *'checksum mismatch for yarn.lock'* ]]
}
