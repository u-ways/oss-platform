#!/usr/bin/env bats
# Tests for the contribution files: pull request template, release categories and the
# project version.

load helpers

setup() {
  common_setup
}

@test "the pull request template has the four headings in order, each with a prompt" {
  template="$REPO_ROOT/.github/PULL_REQUEST_TEMPLATE.md"
  run grep -E '^### ' "$template"
  [ "${lines[0]}" = "### What 💡" ]
  [ "${lines[1]}" = "### Why 🤔" ]
  [ "${lines[2]}" = "### How 📖" ]
  [ "${lines[3]}" = "### Test 🧪" ]
  [ "${lines[4]}" = "### Checklist" ]
  [ "$(grep -c '^<!-- ' "$template")" -eq 4 ]
}

@test "the pull request template ends with the three checklist items" {
  run grep -E '^- \[ \] ' "$REPO_ROOT/.github/PULL_REQUEST_TEMPLATE.md"
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = '- [ ] `just check` passes locally.' ]
  [ "${lines[1]}" = "- [ ] Tests prove the change, or it needs none." ]
  [ "${lines[2]}" = "- [ ] The OpenSpec change is updated; no secrets, private references or tool attribution." ]
}

@test "release notes list dependency updates first and everything else last" {
  release="$REPO_ROOT/.github/release.yml"
  [ "$(yq -r '.changelog.categories | length' "$release")" -eq 2 ]
  [ "$(yq -r '.changelog.categories[0].labels[0]' "$release")" = "dependencies" ]
  [ "$(yq -r '.changelog.categories[0].title' "$release")" = "⬆️ Dependency updates" ]
  [ "$(yq -r '.changelog.categories[-1].labels[0]' "$release")" = "*" ]
  [ "$(yq -r '.changelog.categories[-1].title' "$release")" = "🔧 Changes" ]
}

@test ".project-version holds one integer" {
  run cat "$REPO_ROOT/.project-version"
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" =~ ^[0-9]+$ ]]
}
