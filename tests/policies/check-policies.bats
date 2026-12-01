#!/usr/bin/env bats
# Tests for scripts/policies/check-policies.sh. The policy checks run the pinned gator (from
# .tools/bin) against copies of the repository's policies/ tree; the tool, pin and render
# checks use fakes.

load ../helpers

setup() {
  common_setup
  TREE="$BATS_TEST_TMPDIR/policies"
  cp -R "$REPO_ROOT/policies" "$TREE"
  export OSS_POLICIES_DIR="$TREE"
}

policies() {
  run "$REPO_ROOT/scripts/policies/check-policies.sh" "$@"
}

# failed_only <check>: exactly that check failed
failed_only() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL $1:"* ]]
  [ "$(grep -c '^FAIL ' <<<"$output")" -eq 1 ]
}

@test "the repository's policies pass the offline checks" {
  policies tools pins layout suites isolation
  [ "$status" -eq 0 ]
  [[ "$output" == *"5 passed, 0 failed"* ]]
}

@test "a gator of another version fails with the installer hint" {
  fake gator 'echo "gator version v3.22.0 (Feature State: beta), opa/v1.10.0"'
  policies tools
  failed_only tools
  [[ "$output" == *'gator reports "gator version v3.22.0 (Feature State: beta), opa/v1.10.0", but v3.23.1 is pinned; run `just install-tools`'* ]]
}

@test "a missing gator fails with the installer hint" {
  # a PATH with yq and jq but no gator
  mkdir -p "$BATS_TEST_TMPDIR/only"
  for tool in yq jq; do ln -s "$(command -v "$tool")" "$BATS_TEST_TMPDIR/only/$tool"; done
  PATH="$BATS_TEST_TMPDIR/only:/usr/bin:/bin" run "$REPO_ROOT/scripts/policies/check-policies.sh" tools
  [ "$status" -eq 1 ]
  [[ "$output" == *'gator is not installed (pinned v3.23.1); run `just install-tools`'* ]]
}

@test "a template change that lets a denied example through names the suite and the case" {
  yq -i '.spec.targets[0].code[0].source.rego |= sub("commit_sha == \"\"", "false")' "$TREE/code-coverage/template.yaml"
  policies suites
  failed_only suites
  [[ "$output" == *"denied-deployment-missing-sha"* ]]
  [[ "$output" == *"code-coverage/suite.yaml"* ]]
}

@test "an allowed example that another policy denies fails the isolation check" {
  yq -i 'del(.spec.template.spec.securityContext.runAsUser)' "$TREE/code-coverage/examples/allowed-deployment.yaml"
  policies isolation
  failed_only isolation
  [[ "$output" == *"policies/code-coverage/examples/allowed-deployment.yaml: an allowed example, but denied by enforce-falco-root-prevention"* ]]
}

@test "a denied example that another policy also denies fails the isolation check" {
  yq -i '.spec.template.spec.containers[0].image = "busybox:1.37"' "$TREE/code-coverage/examples/denied-deployment-missing-sha.yaml"
  policies isolation
  failed_only isolation
  [[ "$output" == *"policies/code-coverage/examples/denied-deployment-missing-sha.yaml: must be denied by enforce-code-coverage-simple only, but was denied by [enforce-code-coverage-simple, enforce-vulnerability-scanning]"* ]]
}

@test "the isolation check skips examples/reviews/, which only gator verify can run" {
  fake gator 'if [[ "$1" == test ]]; then echo null; fi'
  ls "$TREE"/*/examples/reviews/*.yaml >/dev/null
  policies isolation
  grep -q '^gator test ' "$CALLS"
  run ! grep -q 'examples/reviews/' "$CALLS"
  # every call closes stdin, so gator never waits on an open pipe
  [ "$(grep -c '^gator test ' "$CALLS")" -eq "$(find "$TREE" -path '*/examples/*.yaml' -not -path '*/reviews/*' | wc -l)" ]
}

@test "a layout problem fails the layout check" {
  rm "$TREE/cell-labels/suite.yaml"
  policies layout
  failed_only layout
  [[ "$output" == *"policies/cell-labels: missing suite.yaml"* ]]
}

@test "a missing or malformed pin fails the pins check and names the key" {
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  grep -v '^GATEKEEPER_CRDS_IMAGE_DIGEST=' "$REPO_ROOT/versions.env" >"$OSS_PLATFORM_VERSIONS_FILE"
  policies pins
  failed_only pins
  [[ "$output" == *"versions.env: missing GATEKEEPER_CRDS_IMAGE_DIGEST"* ]]
  sed 's/^GATEKEEPER_IMAGE_DIGEST=.*/GATEKEEPER_IMAGE_DIGEST=v3.23.1/' "$REPO_ROOT/versions.env" >"$OSS_PLATFORM_VERSIONS_FILE"
  policies pins
  failed_only pins
  [[ "$output" == *"GATEKEEPER_IMAGE_DIGEST must be sha256:<64 lower-case hex digits>"* ]]
}

@test "a rendered image without a digest fails the render check" {
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts" OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  mkdir -p "$OSS_CHART_CACHE"
  printf 'chart\n' >"$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz"
  sed "s/^GATEKEEPER_CHART_SHA256=.*/GATEKEEPER_CHART_SHA256=$(sha256sum "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" | cut -d' ' -f1)/" \
    "$REPO_ROOT/versions.env" >"$OSS_PLATFORM_VERSIONS_FILE"
  fake helm 'printf "kind: Deployment\nspec:\n  template:\n    spec:\n      containers:\n        - image: openpolicyagent/gatekeeper:v3.23.1\n"'
  policies render
  failed_only render
  [[ "$output" == *"images not pinned by tag@digest: openpolicyagent/gatekeeper:v3.23.1"* ]]
  grep -q "^helm template gatekeeper $OSS_CHART_CACHE/gatekeeper-3.23.1.tgz --namespace gatekeeper-system --values $REPO_ROOT/platform/gatekeeper/values.yaml --set-string image.release=v3.23.1@sha256:" "$CALLS"
}

@test "an unknown check is refused" {
  policies nonesuch
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown check 'nonesuch'"* ]]
}
