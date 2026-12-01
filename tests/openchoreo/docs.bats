#!/usr/bin/env bats
# docs/platform-core.md keeps its required sections (spec: Layer documentation); the docs
# check of check-lint proves that every `just` recipe it names exists.

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the layer's documentation passes as committed" {
  run_checks docs
  [ "$status" -eq 0 ]
}

@test "a missing section fails and is named" {
  sed -i 's/^## MCP$/## Model context/' "$ROOT_COPY/docs/platform-core.md"
  run_checks docs
  [ "$status" -ne 0 ]
  [[ "$output" == *"has no '## … MCP' section"* ]]
}

@test "the documentation says the header token is an admin token valid for one hour" {
  grep -q 'it is an admin token' "$REPO_ROOT/docs/platform-core.md"
  grep -q 'valid for one hour' "$REPO_ROOT/docs/platform-core.md"
}
