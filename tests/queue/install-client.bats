load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{queue,lib}
  cp "$REPO_ROOT/scripts/lib/common.sh" scripts/lib/
  cp "$REPO_ROOT/scripts/queue/install-client.sh" scripts/queue/
  cp "$REPO_ROOT/versions.env" .
  export FAKE_CURL_FILE="$PWD/wheel"
  printf 'fixture' >wheel
  fake curl
}

@test "the queue wheel is pinned, atomic and usable without a network" {
  run scripts/queue/install-client.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'checksum mismatch'* ]]
  [ ! -f .tools/queue/nats.whl ]
  sed -i "s/^NATS_PY_SHA256_ANY=.*/NATS_PY_SHA256_ANY=$(sha256sum wheel | cut -d' ' -f1)/" versions.env
  scripts/queue/install-client.sh
  cmp wheel .tools/queue/nats.whl
  before="$(calls)"
  scripts/queue/install-client.sh --check
  run scripts/queue/install-client.sh --force
  [ "$status" -ne 0 ]
  echo drift >>.tools/queue/nats.whl
  run scripts/queue/install-client.sh --check
  [ "$status" -ne 0 ]
  [ "$(calls)" = "$before" ]
}
