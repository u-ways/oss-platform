#!/usr/bin/env bats
# Tests for scripts/check-docs.sh against a scratch repository.

load helpers

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$FIX/docs/adr" "$FIX/openspec/changes/add-platform-foundation" "$FIX/openspec/changes/archive"
  printf '# Show nodes\n[group('"'"'check'"'"')]\nshow-nodes:\n    true\n' >"$FIX/justfile"
  cat >"$FIX/README.md" <<'MD'
# Fixture

See [the plan](docs/plan.md), [a heading](docs/plan.md#goals), [upstream](https://example.org)
and [mail](mailto:x@example.org). Run `just show-nodes` or:

```bash
just show-nodes   # just is the only command surface
```

Inline `[not a link](nowhere.md)` is code.

## Roadmap

| Change | Delivers | Status |
| --- | --- | --- |
| `add-platform-foundation` | The cluster | Planned |
MD
  printf '# Plan\n\n## Goals\n' >"$FIX/docs/plan.md"
  printf '@AGENTS.md\n' >"$FIX/CLAUDE.md"
  printf '# Agents\n\n## Where the truth lives\n\n## Binding rules\n' >"$FIX/AGENTS.md"
  cat >"$FIX/docs/adr/README.md" <<'MD'
# Decisions

| ADR | Decision | Status |
| --- | --- | --- |
| [001](001-pick-a-thing.md) | Pick a thing | Accepted |
MD
  adr 001-pick-a-thing.md Accepted
  adr 000-template.md '<Status>'
  cat >"$FIX/docs/capstone.md" <<'MD'
# Capstone

| ID | Capstone item | Source | Delivered by | Proof |
| --- | --- | --- | --- | --- |
| M8-1 | Rollouts installed | M8 | `add-platform-foundation` | later |
| GAP-3 | JWT | Beyond | `u-ways/fastapi-app-template` | later |
MD
  make_repo "$FIX"
}

adr() {
  printf '# ADR\n\n| Status | Date | Owner | Deciders | Ticket |\n| --- | --- | --- | --- | --- |\n| %s | 2026-12-01 | u-ways | u-ways | none |\n' "$2" >"$FIX/docs/adr/$1"
}

check_docs() {
  "$REPO_ROOT/scripts/check-docs.sh" "$FIX"
}

@test "the repository's docs pass" {
  run "$REPO_ROOT/scripts/check-docs.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a conforming fixture passes" {
  run check_docs
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a broken relative link is named with the file and line" {
  printf '\nSee [gone](docs/gone.md).\n' >>"$FIX/README.md"
  run check_docs
  [ "$status" -eq 1 ]
  [[ "$output" == "README.md:18: broken link docs/gone.md" ]]
}

@test "a link in a sub-folder resolves from that folder" {
  printf '\nBack to [the plan](../plan.md) and [missing](../nope.md).\n' >>"$FIX/docs/adr/README.md"
  run check_docs
  [ "$status" -eq 1 ]
  [[ "$output" == "docs/adr/README.md:7: broken link ../nope.md" ]]
}

@test "links under openspec/ are not checked" {
  printf '[gone](missing.md)\n' >"$FIX/openspec/changes/add-platform-foundation/proposal.md"
  run check_docs
  [ "$status" -eq 0 ]
}

@test "an unknown recipe in a code span or fenced block is named" {
  printf '\nRun `just make-coffee`.\n\n```bash\nCI=true just brew-tea now\n```\n' >>"$FIX/README.md"
  run check_docs
  [ "$status" -eq 1 ]
  [[ "$output" == *"README.md:18: just make-coffee is not a recipe"* ]]
  [[ "$output" == *"README.md:21: just brew-tea is not a recipe"* ]]
}

@test "recipes in ADRs are not checked" {
  printf '\nWe ran `just old-recipe` once.\n' >>"$FIX/docs/adr/001-pick-a-thing.md"
  run check_docs
  [ "$status" -eq 0 ]
}

@test "an ADR missing from the index is named" {
  adr 004-example.md Proposed
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "docs/adr/004-example.md:1: not listed in docs/adr/README.md" ]
}

@test "an ADR with a bad status is named" {
  adr 001-pick-a-thing.md Done
  run check_docs
  [ "$status" -eq 1 ]
  [[ "$output" == *"docs/adr/001-pick-a-thing.md:1: the header table's Status must be Proposed, Accepted, Superseded or Deprecated (found 'Done')"* ]]
}

@test "CLAUDE.md must be exactly @AGENTS.md" {
  printf '@AGENTS.md\nmore\n' >"$FIX/CLAUDE.md"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "CLAUDE.md:1: must exist and contain exactly the line @AGENTS.md" ]
  rm "$FIX/CLAUDE.md"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "CLAUDE.md:1: must exist and contain exactly the line @AGENTS.md" ]
}

@test "AGENTS.md must have both headings" {
  printf '# Agents\n\n## Binding rules\n' >"$FIX/AGENTS.md"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "AGENTS.md:1: must exist and have the heading '## Where the truth lives'" ]
}

@test "a roadmap row out of step with the archive is named" {
  mkdir -p "$FIX/openspec/changes/archive/2026-12-02-add-platform-foundation"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "README.md:16: roadmap row add-platform-foundation reads 'Planned' but should read Done" ]
  sed -i 's/| The cluster | Planned |/| The cluster | Done |/' "$FIX/README.md"
  run check_docs
  [ "$status" -eq 0 ]
}

@test "a duplicate capstone ID is named" {
  printf '| M8-1 | Again | M8 | `add-platform-foundation` | later |\n' >>"$FIX/docs/capstone.md"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "docs/capstone.md:7: duplicate ID M8-1 (first on line 5)" ]
}

@test "an unknown delivering change is named, and owner/repo is accepted" {
  printf '| M8-9 | Traffic | M8 | `add-traffic-split`, `u-ways/other-repo` | later |\n' >>"$FIX/docs/capstone.md"
  run check_docs
  [ "$status" -eq 1 ]
  [ "$output" = "docs/capstone.md:7: M8-9 is delivered by add-traffic-split, which is not a change under openspec/changes/ or its archive" ]
}

@test "an archived delivering change is accepted" {
  mv "$FIX/openspec/changes/add-platform-foundation" "$FIX/openspec/changes/archive/2026-12-02-add-platform-foundation"
  sed -i 's/| The cluster | Planned |/| The cluster | Done |/' "$FIX/README.md"
  run check_docs
  [ "$status" -eq 0 ]
}
