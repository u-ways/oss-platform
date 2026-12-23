load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{portal,lib,queue} dist/static overlay tests/portal examples/payments-receipts
  printf '[]' >overlay/registrations.json
  printf 'fixture' >examples/payments-receipts/asyncapi.yaml
  cp "$REPO_ROOT/scripts/queue/catalogue.cjs" scripts/queue/
  cp "$REPO_ROOT/tests/portal/"{openchoreo,image}.cjs tests/portal/
  printf 'catalogue' >overlay/catalog-backend-module-openchoreo.cjs
  printf 'policy' >overlay/permission-backend-module-openchoreo-policy.cjs
  printf 'fixture' >overlay/other-file
  cp "$REPO_ROOT/scripts/lib/"{common,delegate}.sh scripts/lib/
  cp "$REPO_ROOT/scripts/portal/package-portal.sh" scripts/portal/
  cp "$REPO_ROOT/versions.env" .
  printf 'application' >dist/static/app.js
  printf 'template' >dist/index.html.tmpl
  printf '{}' >dist/.config-schema.json
  printf 'fixture' >config.yaml
  printf 'fixture' >stock.html
  printf 'fixture' >.env
  # The real script empties the environment, including the test log path.
  cat >bin/docker <<'DOCKER'
#!/usr/bin/env bash
set -eu
[[ $DOCKER_HOST == unix:///var/run/docker.sock && $DOCKER_CONFIG == "$HOME" && ! -e "$HOME/config.json" ]]
[[ -z ${GITHUB_TOKEN:-} && -z ${DOCKER_CONTEXT:-} && -z ${DOCKER_AUTH_CONFIG:-} ]]
if [[ $1 == run ]]; then
  [[ "$*" == *"--network=none --read-only --tmpfs /tmp:"* && "$*" == *"--entrypoint /nodejs/bin/node localhost/oss-platform/portal:"* ]]
  payload="$(cat)"
  [[ "$payload" == *"const registrations = []"* && "$payload" == *"readReceiptCatalogue()"* && "$payload" == *"createBackend()"* ]]
  exit
fi
if [[ $1 == image && $2 == inspect ]]; then
  printf 'sha256:%064d\n' 1
  exit
fi
[[ $1 == build && $2 == --network=none && $3 == --tag && $4 =~ ^localhost/oss-platform/portal:[0-9a-f]{64}$ && $5 == . && $# == 5 ]]
[[ $(find . -type f | sort) == "$(printf '%s\n' ./Dockerfile ./catalog-backend-module-openchoreo.cjs ./dist/.config-schema.json ./dist/index.html.tmpl ./dist/static/app.js ./permission-backend-module-openchoreo-policy.cjs)" ]]
grep -Fqx 'COPY --chown=1000:1000 dist/ /app/packages/app/dist/' Dockerfile
head -n 1 Dockerfile
DOCKER
  chmod +x bin/docker
}

@test "local packaging isolates Docker and overlays only the tested frontend and two backend modules" {
  export GITHUB_TOKEN=fixture DOCKER_HOST=tcp://remote.invalid DOCKER_AUTH_CONFIG=fixture DOCKER_CONTEXT=remote
  version="$(sed -n 's/^OPENCHOREO_VERSION=//p' versions.env)"
  digest="$(sed -n 's/^PORTAL_STOCK_IMAGE_DIGEST=//p' versions.env)"
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -eq 0 ]
  [[ "$output" == *"FROM ghcr.io/openchoreo/openchoreo-ui:v$version@$digest"* ]]
  [[ "$output" == *'Built local image localhost/oss-platform/portal:'* ]]
  read -r tag id <.render/portal/receipt
  [[ $tag =~ ^[0-9a-f]{64}$ && $output == *"just preview-portal $tag"* && $id == "$(printf 'sha256:%064d' 1)" ]]
  first="$output"
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$output" = "$first" ]
  printf 'changed' >dist/static/app.js
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -eq 0 ]
  [ "$output" != "$first" ]
}

@test "packaging rejects foreign files, source maps, symlinks and an incomplete dist" {
  for file in dist/.env dist/static/app.js.map dist/static/fake.test.js; do
    touch "$file"
    run scripts/portal/package-portal.sh dist config.yaml overlay
    [ "$status" -ne 0 ]
    [[ "$output" == *'unexpected portal image payload'* ]]
    rm "$file"
  done
  ln -s ../stock.html dist/stock.html
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -ne 0 ]
  [[ "$output" == *'unexpected portal image payload'* ]]
  rm dist/stock.html dist/.config-schema.json
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -ne 0 ]
  [[ "$output" == *'unexpected portal image payload'* ]]
}

@test "server packaging is refused before reaching the Docker client" {
  export OSS_PLATFORM_SERVER=local
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -ne 0 ]
  [[ "$output" == *'on the workstation'* ]]
}

@test "packaging refuses missing or linked backend modules" {
  rm overlay/catalog-backend-module-openchoreo.cjs
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -ne 0 ]
  ln -s other-file overlay/catalog-backend-module-openchoreo.cjs
  run scripts/portal/package-portal.sh dist config.yaml overlay
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing tested module"* ]]
}
