load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{lib,portal} .render/portal
  cp "$REPO_ROOT/scripts/lib/"{common,delegate}.sh scripts/lib/
  cp "$REPO_ROOT/scripts/portal/preview-portal.sh" scripts/portal/
  tag="$(printf '%064d' 1)"
  id="$(printf 'sha256:%064d' 2)"
  printf '%s %s\n' "$tag" "$id" >.render/portal/receipt
  cat >bin/docker <<'DOCKER'
#!/usr/bin/env bash
set -eu
[[ $DOCKER_HOST == unix:///var/run/docker.sock && $DOCKER_CONFIG == "$HOME" && ! -e "$HOME/config.json" ]]
[[ -z ${GITHUB_TOKEN:-} && -z ${DOCKER_CONTEXT:-} && -z ${DOCKER_AUTH_CONFIG:-} ]]
[[ ${*: -1} == "localhost/oss-platform/portal:$(printf '%064d' 1)" ]]
case "$1 $2" in
  "image inspect") printf 'sha256:%064d\n' 2 ;;
  "image save") echo 'image payload' ;;
  *) exit 1 ;;
esac
DOCKER
  chmod +x bin/docker
  fake just 'cat'
}

@test "the workstation sends the tested image through the delegated recipe without Docker settings" {
  export GITHUB_TOKEN=fixture DOCKER_HOST=tcp://remote.invalid DOCKER_AUTH_CONFIG=fixture DOCKER_CONTEXT=remote
  run scripts/portal/preview-portal.sh "$tag"
  [ "$status" -eq 0 ]
  [ "$output" = 'image payload' ]
  [ "$(calls)" = "just switch-portal $tag $id" ]
}

@test "a missing receipt, other build or changed image cannot start a preview" {
  run scripts/portal/preview-portal.sh latest
  [ "$status" -ne 0 ]
  run scripts/portal/preview-portal.sh "$(printf '%064d' 2)"
  [ "$status" -ne 0 ]
  printf '%s sha256:%064d\n' "$tag" 3 >.render/portal/receipt
  run scripts/portal/preview-portal.sh "$tag"
  [ "$status" -ne 0 ]
  rm .render/portal/receipt
  run scripts/portal/preview-portal.sh "$tag"
  [ "$status" -ne 0 ]
  [ -z "$(calls)" ]
}

@test "a server refuses to initiate the workstation relay" {
  export OSS_PLATFORM_SERVER=local
  run scripts/portal/preview-portal.sh "$tag"
  [ "$status" -ne 0 ]
  [ -z "$(calls)" ]
}

@test "delegation forwards the archive intact to the remote server recipe" {
  cp -R "$REPO_ROOT/just" "$REPO_ROOT/justfile" .
  cp "$REPO_ROOT/scripts/portal/switch-portal.sh" scripts/portal/
  cp "$REPO_ROOT/scripts/"{sync-server,on-server}.sh scripts/
  mv bin/just bin/record-just
  fake rsync
  fake ssh 'if [[ $1 == "-n" ]]; then exit 0; fi
    [[ "$*" == *"switch-portal"* ]] || exit 1
    cat >"$BATS_TEST_TMPDIR/received"'
  run just preview-portal "$tag"
  [ "$status" -eq 0 ]
  [ "$(cat received)" = 'image payload' ]
}
