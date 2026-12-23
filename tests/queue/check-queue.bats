load ../helpers

@test "checks reject a floating or mismatched broker before fetching anything" {
  common_setup
  fake helm
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/version"
  sed 's/^NATS_SERVER_VERSION=.*/NATS_SERVER_VERSION=0.0.1/' "$REPO_ROOT/versions.env" >"$OSS_PLATFORM_VERSIONS_FILE"
  run "$REPO_ROOT/scripts/queue/check-queue.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'invalid NATS image pin'* ]]
  [ -z "$(calls)" ]
}
