#!/usr/bin/env bats
# Tests for scripts/check-lint.sh, run in a scratch repository that holds a copy of scripts/.

load helpers

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$FIX"
  cp -R "$REPO_ROOT/scripts" "$FIX/"
  # each copied script is covered by one stand-in test
  find "$FIX/scripts" -name '*.sh' | while IFS= read -r s; do
    rel="${s#"$FIX"/scripts/}"
    mkdir -p "$FIX/tests/$(dirname "$rel")"
    printf '#!/usr/bin/env bats\n@test "x" { true; }\n' >"$FIX/tests/${rel%.sh}.bats"
  done
  printf '.env\n' >"$FIX/.gitignore"
  make_repo "$FIX"
}

lint() {
  (cd "$FIX" && scripts/check-lint.sh "$@")
}

@test "selected steps print PASS lines and a summary" {
  run lint gitignore script-tests
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS gitignore" ]
  [ "${lines[1]}" = "PASS script-tests" ]
  [ "${lines[2]}" = "2 passed, 0 failed" ]
}

@test "every step runs after a failure, and the run fails" {
  printf '!keep\n' >>"$FIX/.gitignore"
  printf '#!/usr/bin/env bash\necho $1\n' >"$FIX/scripts/warn.sh"
  run lint shellcheck gitignore script-tests
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL shellcheck: "* ]]
  [[ "$output" == *"FAIL gitignore: .gitignore:2:!keep (negation patterns are not allowed"* ]]
  [[ "$output" == *"FAIL script-tests: scripts/warn.sh has no test"* ]]
  [ "${lines[-1]}" = "0 passed, 3 failed" ]
}

@test "a script without a test is named with the expected test path" {
  mkdir -p "$FIX/scripts/foundation"
  printf '#!/usr/bin/env bash\n' >"$FIX/scripts/foundation/probe.sh"
  run lint script-tests
  [ "$status" -eq 1 ]
  [[ "$output" == *"scripts/foundation/probe.sh has no test: add tests/foundation/probe.bats"* ]]
}

@test "a covers line counts as a test" {
  mkdir -p "$FIX/scripts/foundation"
  printf '#!/usr/bin/env bash\n' >"$FIX/scripts/foundation/probe.sh"
  printf '#!/usr/bin/env bats\n# covers: scripts/foundation/probe.sh\n@test "x" { true; }\n' >"$FIX/tests/probes.bats"
  run lint script-tests
  [ "$status" -eq 0 ]
}

@test "ignored files are not linted" {
  printf '!x\n' >"$FIX/.env"
  mkdir -p "$FIX/scripts/foundation"
  printf 'scripts/foundation/\n' >>"$FIX/.gitignore"
  printf '#!/usr/bin/env bash\n' >"$FIX/scripts/foundation/probe.sh"
  run lint script-tests
  [ "$status" -eq 0 ]
}

@test "the python step lints Python files with ruff and the rules in tools/pyproject.toml" {
  mkdir -p "$FIX/tools/.venv/bin" "$FIX/scripts/x"
  ln -s "$REPO_ROOT/tools/.venv/bin/ruff" "$FIX/tools/.venv/bin/ruff"
  cp "$REPO_ROOT/tools/pyproject.toml" "$FIX/tools/"
  printf 'import os\n\n\ndef f():\n    return 1\n' >"$FIX/scripts/x/tool.py"
  run lint python
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL python: scripts/x/tool.py:1:8: F401"* ]]
  printf 'def f():\n    return 1\n' >"$FIX/scripts/x/tool.py"
  run lint python
  [ "$status" -eq 0 ]
  [ ! -e "$FIX/.ruff_cache" ]
}

@test "the python step leaves the CLI's own uv project to just lint-cli" {
  mkdir -p "$FIX/tools/.venv/bin" "$FIX/cli/src/osp"
  ln -s "$REPO_ROOT/tools/.venv/bin/ruff" "$FIX/tools/.venv/bin/ruff"
  cp "$REPO_ROOT/tools/pyproject.toml" "$FIX/tools/"
  printf 'def f():\n    try:\n        return 1\n    except ValueError, TypeError:\n        return 2\n' >"$FIX/cli/src/osp/x.py"
  run lint python
  [ "$status" -eq 0 ]
}

@test "an unknown step is rejected" {
  run lint nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown step 'nonesuch'"* ]]
}

@test "a missing tool fails its step with a hint" {
  run env PATH="/usr/bin:/bin" bash -c "cd '$FIX' && scripts/check-lint.sh openspec"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL openspec: openspec not found on PATH; run just install-tools"* ]]
}

# dependabot_fixture: the repository's Dependabot config, check-jsonschema from this checkout,
# and uv projects in tools/ and cli/
dependabot_fixture() {
  mkdir -p "$FIX/.github" "$FIX/tools/.venv/bin" "$FIX/cli"
  cp "$REPO_ROOT/.github/dependabot.yml" "$FIX/.github/"
  yq -i 'del(.updates[] | select(.directory == "/cli"))' "$FIX/.github/dependabot.yml"
  ln -s "$REPO_ROOT/tools/.venv/bin/check-jsonschema" "$FIX/tools/.venv/bin/check-jsonschema"
  printf 'version = 1\n' >"$FIX/tools/uv.lock"
  printf 'version = 1\n' >"$FIX/cli/uv.lock"
  git -C "$FIX" add -A
}

@test "a uv project without a Dependabot entry is named" {
  dependabot_fixture
  run lint dependabot
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL dependabot: cli/uv.lock has no Dependabot uv entry for /cli"* ]]
  [[ "$output" != *"tools/uv.lock"* ]]
}

@test "every uv project with an entry passes the schema and the entry rule" {
  dependabot_fixture
  printf '  - package-ecosystem: uv\n    directory: /cli\n    schedule:\n      interval: weekly\n' >>"$FIX/.github/dependabot.yml"
  run lint dependabot
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "PASS dependabot" ]
}

@test "a Dependabot config that breaks the schema fails" {
  dependabot_fixture
  rm "$FIX/cli/uv.lock"
  sed -i 's/package-ecosystem: uv/package-ecosystem: uvx/' "$FIX/.github/dependabot.yml"
  run lint dependabot
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL dependabot"* ]]
}

@test "the Dependabot config has weekly schedules, a 7-day cooldown, the label and commit prefixes" {
  config="$REPO_ROOT/.github/dependabot.yml"
  [ "$(yq -r '[.updates[].package-ecosystem] | join(" ")' "$config")" = "github-actions uv uv" ]
  [ "$(yq -r '[.updates[].directory] | join(" ")' "$config")" = "/ /tools /cli" ]
  [ "$(yq -r '[.updates[].schedule.interval] | unique | join(" ")' "$config")" = "weekly" ]
  [ "$(yq -r '[.updates[].cooldown.default-days] | unique | join(" ")' "$config")" = "7" ]
  [ "$(yq -r '[.updates[].labels[]] | unique | join(" ")' "$config")" = "dependencies" ]
  [ "$(yq -r '[.updates[].commit-message.prefix] | join(" ")' "$config")" = "ci build build" ]
  [ "$(yq -r '.updates[0].groups.github-actions.patterns[0]' "$config")" = "*" ]
}
