# Proposal

## Why

oss-platform holds only a licence, yet nine further OpenSpec changes will build an
open-source internal developer platform in it, most of them run by automation on a
headless server that is reachable only over ssh. Without one agreed skeleton for how
commands run, where versions are pinned, what CI enforces, how `main` is protected and
where specs and decisions live, every change would invent its own and the repository
would drift from its first week. This change lays that skeleton before anything else,
and writes the extension points later changes use into the spec, so they outlive this
change's design notes.

## What Changes

- **Entry points.** `README.md` (pitch, Quick start, annotated Layout, roadmap, links to
  `docs/masterplan.drawio` with its PNGs and to `docs/capstone.md`), `AGENTS.md`
  (binding rules for agents and humans) and `CLAUDE.md`, which only imports `AGENTS.md`.
- **One command surface.** A root `justfile` with a strict bash shell, `default` listing
  the recipes, `[verb]-[noun]` names in groups, and capability recipes imported from
  `just/<capability>.just`. Recipes with the `server` group are delegated: on the
  workstation they sync the working tree (filtered by `.gitignore` and git's personal
  excludes) to `~/oss-platform` on the server and run the same recipe there over ssh,
  parsed by bash whatever the login shell. On the server, and wherever
  `OSS_PLATFORM_SERVER=local` (CI included), they run in place. One server recipe runs
  at a time per server, and a sync waits for a running one.
- **One versions file.** `versions.env` holds every pin, in a checked format: each tool's
  version and SHA-256 (or git commit), shared version keys, and the tool groups
  `TOOLS_CHECK` and `TOOLS_SERVER`. `just install-tools` installs the check tools into a
  shared store with links in the checkout's `.tools/bin`, and `just setup-server`
  installs the server tools on the server with links in `~/.local/bin`. Both work
  without sudo, refuse any download whose checksum differs, and are safe to run in
  parallel worktrees.
- **Offline checks and CI.** `just check` runs `check-lint` (shellcheck, yamllint,
  actionlint, workflow conventions, Dependabot schema, versions format, justfile format
  and conventions for every `*.just` file, SHA-pinned actions, JSON, a test for every
  script, documentation links and headings, ADR index, `openspec validate --all --strict`)
  and `check-tests` (bats). `.github/workflows/ci.yml` calls only these recipes and
  reports one stable `Result` check. Later changes extend `check`.
- **Shared security workflow.** `.github/workflows/security.yml` calls
  `u-ways/oss-security-workflows`' `security.yml`, pinned by SHA, and its
  `Security / Result` check is required on `main`.
- **Repository protection as code.** `.github/rulesets/main.json` and
  `.github/rulesets/release-tags.json`, `.github/repository.json`, and the recipes
  `apply-rulesets`, `diff-rulesets` and `apply-repo-settings`: pull request required,
  `Result` and `Security / Result` required, squash only, linear history, signed
  commits, no approvals needed, bypass for the repository admin on pull requests only,
  immutable releases. `diff-rulesets` also reports any recent bypass on `main`.
- **Checked merges.** `just merge-pr <number>` merges only when every required check
  passed on the pull request's head commit, and then through GitHub's auto-merge bound to
  that commit.
- **Contribution conventions.** A What 💡 / Why 🤔 / How 📖 / Test 🧪 pull request template
  with a three-item checklist, Dependabot for GitHub Actions and every uv project, and
  release-note categories.
- **Release approach.** `.project-version` holds the major version; every push to `main`
  redrafts the next `vX.Y.Z` release; publishing the draft creates its tag, and
  immutable releases lock it. `docs/RELEASING.md` describes it.
- **Decisions.** `docs/adr/README.md` (rules and index), `000-template.md`, ADR 001 "Build
  the IDP on OpenChoreo", ADR 002 "Adopt spec-driven development with OpenSpec" and ADR
  003 "Use just as the only command surface".
- **Capstone coverage.** `docs/capstone.md`, seeded with each capstone item under a
  stable ID and the change that will deliver it. `add-capstone-demo` extends the same
  file with proof.
- **Contract for later changes.** A spec requirement names the extension points: tool
  pins, capability recipe files, capability scripts and tests, `check-<noun>` recipes,
  CI jobs in the `Result` gate, and the shared helpers in `scripts/lib/`.

## Capabilities

### New Capabilities

- `repository-workflow`: how work happens in this repository: the command surface and
  server delegation, pinned tool installation, offline checks and CI, the shared security
  gate, repository protection and merging as code, contribution and release conventions,
  agent rules, decision records and the contract for later changes.

### Modified Capabilities

None.

## Impact

- **Files.** New files only: the list above plus `scripts/`, `tests/`, `tools/`,
  `.github/actionlint.yaml`, `.gitignore`, `.gitattributes`, `.editorconfig`,
  `.env.example` and `.yamllint.yaml`.
- **GitHub.** Applying the settings and rulesets changes how `u-ways/oss-platform`
  accepts work: no direct pushes to `main`, squash merges only, signed commits, `Result`
  and `Security / Result` must pass, auto-merge on, and published releases immutable.
- **Server.** A disposable working copy at `~/oss-platform`, a tool store at
  `~/.local/share/oss-platform`, a lock at `~/.local/state/oss-platform/server.lock` and
  links in `~/.local/bin`. No sudo, no cluster changes, no GitHub credentials on the
  server.
- **Pinned dependencies.** just 1.59.0, ShellCheck 0.11.0, actionlint 1.7.12, yq 4.54.3,
  OpenSpec 2.2.0, uv 0.13.10, bats-core 1.14.0 (commit `eb7f42f8…`), yamllint 1.38.0,
  check-jsonschema 0.40.0, `actions/checkout` v7.0.1, the `ubuntu-26.04` runner and the
  first release of `u-ways/oss-security-workflows`.
- **Prerequisite.** `u-ways/oss-security-workflows` must have published its first
  release before this change can merge.
- **Later changes** extend the skeleton only through the extension points in the spec:
  `versions.env` and the installer table, `TOOLS_CHECK` and `TOOLS_SERVER`,
  `just/<capability>.just`, `scripts/<capability>/` and `tests/<capability>/`, the `check`
  recipe, the `Result` gate, the README Layout and Roadmap, `docs/capstone.md`, and the
  masterplan's roadmap page.

## Out of scope

- The cluster, OpenChoreo, guardrails, delivery, observability, tenancy and the `osp`
  CLI: each has its own change. Host prerequisite checks (docker, cgroup, BTF) belong to
  `add-platform-foundation`'s `verify-host`.
- The masterplan diagram itself: it is drawn separately. This change links it and adds
  the recipe that re-exports its PNGs.
- The shared security workflow's content: it lives in `u-ways/oss-security-workflows`.
- Renovate (its app cannot be installed unattended), merge queues (not available on
  user-owned repositories), required approvals and CODEOWNERS (single maintainer),
  Dependabot auto-merge, a documentation site, automatic pruning of old tool versions,
  and tool pins for macOS or arm64.

## Sources

- just manual, `recipe_name()` (1.53.0), `[group]`, `import`, `[positional-arguments]`,
  dotenv lookup: https://github.com/casey/just/blob/1.59.0/README.md
- OpenSpec v2.2.0 release and binaries: https://github.com/Fission-AI/OpenSpec/releases/tag/v2.2.0
- GitHub rulesets REST API: https://docs.github.com/en/rest/repos/rules
- Ruleset bypass behaviour: https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository
- Repository rule suites REST API: https://docs.github.com/en/rest/repos/rule-suites
- Immutable releases: https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases
  and "Enable immutable releases" in https://docs.github.com/en/rest/repos/repos
- Source code archive stability: https://docs.github.com/en/repositories/working-with-files/using-files/downloading-source-code-archives
- Reusable workflows: https://docs.github.com/en/actions/using-workflows/reusing-workflows
- actionlint configuration (`self-hosted-runner.labels`): https://github.com/rhysd/actionlint/blob/v1.7.12/docs/config.md
- `gh pr merge --auto` and `--match-head-commit`: https://github.com/cli/cli/blob/v2.102.0/pkg/cmd/pr/merge/merge.go
- Dependabot options: https://docs.github.com/en/code-security/dependabot/working-with-dependabot/dependabot-options-reference
- rsync filter rules (`dir-merge`): https://download.samba.org/pub/rsync/rsync.1#FILTER_RULES
- GitHub-hosted runner images (`ubuntu-26.04`): https://github.com/actions/runner-images
