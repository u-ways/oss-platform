# covers: scripts/portal/stage-portal.sh
# covers: scripts/portal/install-portal-tools.sh
load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{portal,lib} platform/{portal,foundation,openchoreo/control-plane}
  cp "$REPO_ROOT/scripts/lib/common.sh" scripts/lib/
  cp "$REPO_ROOT/scripts/portal/"*.sh scripts/portal/
  cp "$REPO_ROOT/versions.env" .
  cp "$REPO_ROOT/platform/foundation/ports.tsv" platform/foundation/
  cp "$REPO_ROOT/platform/openchoreo/control-plane/values-control-plane.yaml" platform/openchoreo/control-plane/
  mkdir -p examples/payments-receipts
  cp "$REPO_ROOT/examples/payments-receipts/asyncapi.yaml" examples/payments-receipts/
}

@test "the frontend pins only the digest of the application's own document" {
  scripts/portal/stage-portal.sh original
  expected="$(sha256sum examples/payments-receipts/asyncapi.yaml | cut -d' ' -f1)"
  [ "$(cat original/receiptDigest.ts)" = "export const receiptDigest = '$expected'" ]
  echo >>examples/payments-receipts/asyncapi.yaml
  scripts/portal/stage-portal.sh changed
  [ "$(cat original/receiptDigest.ts)" != "$(cat changed/receiptDigest.ts)" ]
}

@test "the same staging step imports only the available modules and uses the apps tunnel" {
  scripts/portal/stage-portal.sh empty
  grep -q 'register(undefined, undefined)' empty/available.ts
  run ! grep -q 'index\|services\|operations' empty/available.ts
  grep -q "suffix: '.openchoreoapis.localhost', port: 19080" empty/gateway.ts
  grep -q "teamsCompanion = 'http://127.0.0.1:8765/'" empty/gateway.ts
  mkdir -p platform/portal/{services,operations}
  touch platform/portal/services/index.tsx
  scripts/portal/stage-portal.sh services
  grep -q 'register(ServiceView, undefined)' services/available.ts
  touch platform/portal/operations/index.tsx
  scripts/portal/stage-portal.sh both
  grep -q 'register(ServiceView, OperationsView)' both/available.ts
  rm platform/portal/services/index.tsx
  scripts/portal/stage-portal.sh operations
  grep -q 'register(undefined, OperationsView)' operations/available.ts
  run scripts/portal/stage-portal.sh both
  [ "$status" -ne 0 ]
}

@test "the portal rejects a changed companion origin or a pairing value in the Support link" {
  sed -i 's#127.0.0.1:8765/#example.invalid/?pair=abc#' platform/openchoreo/control-plane/values-control-plane.yaml
  run scripts/portal/stage-portal.sh dest
  [ "$status" -ne 0 ]
  [[ "$output" == *'invalid Teams companion'* ]]
}

@test "staging rejects an absent or malformed gateway" {
  printf 'apps\t-\t-\t-\t80\t-\t-\thttp://other:80\n' >platform/foundation/ports.tsv
  run scripts/portal/stage-portal.sh dest
  [ "$status" -ne 0 ]
  [[ "$output" == *'invalid apps tunnel'* ]]
}

@test "the offline check requires local tools and never installs dependencies" {
  fake npm
  run scripts/portal/check-portal.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'just install-tools'* ]]
  [ -z "$(calls)" ]
}

@test "the installer refuses unknown flags before changing files" {
  run scripts/portal/install-portal-tools.sh --update
  [ "$status" -ne 0 ]
  [[ "$output" == *'usage:'* ]]
  [ ! -d .tools ]
}

@test "every direct npm pin agrees with the generated lock and the installed package" {
  lock="$REPO_ROOT/.tools/portal/package-lock.json"
  count=0
  while read -r name version integrity; do
    case "$name-$(uname -m)" in
      @esbuild/linux-arm64-x86_64 | @esbuild/linux-arm64-amd64 | @esbuild/linux-x64-arm64 | @esbuild/linux-x64-aarch64) continue ;;
    esac
    count=$((count + 1))
    jq -e --arg name "$name" --arg version "$version" --arg integrity "$integrity" '
      .packages[""].dependencies[$name] == $version and
      .packages["node_modules/" + $name].version == $version and
      .packages["node_modules/" + $name].integrity == $integrity' "$lock" >/dev/null
    [ "$(jq -r .version "$REPO_ROOT/.tools/portal/node_modules/$name/package.json")" = "$version" ]
  done < <(sed -n 's/^PORTAL_NPM_[A-Z0-9_]*="\(.*\)"$/\1/p' versions.env)
  [ "$count" -gt 0 ]
  jq -e --argjson count "$count" '
    (.packages[""].dependencies | length) == $count and (.packages | length) == ($count + 1)
  ' "$lock" >/dev/null
  jq -e --slurpfile lock "$lock" '.dependencies == $lock[0].packages[""].dependencies' \
    "$REPO_ROOT/.tools/portal/package.json" >/dev/null
}

@test "duplicate npm packages cannot override a version by changing the order of the pins" {
  mkdir -p .tools/bin
  ln -s "$REPO_ROOT/.tools/bin/node" .tools/bin/node
  ln -s "$REPO_ROOT/.tools/portal" .tools/portal
  scripts/portal/install-portal-tools.sh --check
  sed -n 's/^PORTAL_NPM_REACT=/PORTAL_NPM_DUPLICATE=/p' versions.env >duplicate
  cat duplicate >>versions.env
  run scripts/portal/install-portal-tools.sh --check
  [ "$status" -ne 0 ]
  [[ "$output" == *'duplicate portal package pin'* ]]
}

@test "a changed direct pin fails offline until the tools are installed again" {
  mkdir -p .tools/{bin,portal}
  ln -s "$REPO_ROOT/.tools/bin/node" .tools/bin/node
  cp "$REPO_ROOT/.tools/portal/package-lock.json" .tools/portal/
  sed -i 's/^PORTAL_NPM_REACT="react [^ ]*/PORTAL_NPM_REACT="react 0.0.1/' versions.env
  run scripts/portal/install-portal-tools.sh --check
  [ "$status" -ne 0 ]
  [[ "$output" == *'portal dependencies changed'* ]]
}
