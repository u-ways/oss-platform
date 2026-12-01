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
