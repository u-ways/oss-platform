# repository-workflow Specification

## Purpose

Defines how work happens in oss-platform: one command surface that also reaches the
platform server, pinned and checksum-verified tools, offline checks enforced by CI,
repository protection kept as code, the conventions for pull requests, merges, releases,
specs, decisions and agents, and the extension points later changes build on.

## Requirements

### Requirement: Single command surface

The repository SHALL expose every routine operation as a recipe of one root `justfile`
that runs recipes with bash in strict mode (`-euo pipefail`). Running `just` with no
arguments MUST list the recipes, grouped, each with a one-line description. CI workflows
and documentation MUST invoke operations through these recipes, except where the
"Continuous integration" requirement names an exception.

#### Scenario: Listing recipes

- **WHEN** a contributor runs `just` with no arguments in the repository
- **THEN** the output lists every public recipe under its group with its description
- **AND** the command exits with status 0

#### Scenario: Strict shell

- **WHEN** a command inside a recipe line fails or reads an unset variable
- **THEN** the recipe stops at that command and `just` exits non-zero

### Requirement: Justfile layout

Recipes SHALL live in the root `justfile` or in files `just/<capability>.just` that the
root `justfile` brings in with `import`. Modules (`mod`) MUST NOT be used, so every recipe
keeps a flat name. Every tracked `justfile` and `*.just` file MUST be in just's canonical
format, and `just check-lint` MUST check each file on its own.

#### Scenario: Badly formatted imported file

- **WHEN** `just/example.just` is imported by the root `justfile` and is not in canonical format
- **THEN** `just check-lint` fails and names `just/example.just`

#### Scenario: Module declaration

- **WHEN** a contributor adds a `mod` line to any justfile
- **THEN** `just check-lint` fails and explains that recipes are imported, not namespaced

### Requirement: Recipe naming and description

Every public recipe except the aggregates `default`, `check` and `verify` MUST be named
`[verb]-[noun]` in lower-case kebab case, MUST have a description comment and MUST belong
to at least one group. A recipe MAY carry several groups. `just check-lint` MUST apply
this rule to imported recipes too and MUST fail when any public recipe breaks it.

#### Scenario: Badly named recipe

- **WHEN** a contributor adds a public recipe named `lint` to `just/example.just`
- **THEN** `just check-lint` fails and names the recipe and the rule it breaks

#### Scenario: Recipe without a description

- **WHEN** a contributor adds a public recipe `show-nodes` with no comment above it
- **THEN** `just check-lint` fails and names `show-nodes`

#### Scenario: Several groups

- **WHEN** a recipe carries the groups `delivery` and `server`
- **THEN** `just check-lint` treats it as a server recipe and accepts it if it has the server recipe shape

### Requirement: Server recipes delegate from the workstation

A recipe that has `server` among its groups, invoked on a machine that is not the server
while `OSS_PLATFORM_SERVER` names an ssh host, SHALL first sync the working tree to that
host and then run `just` with the same recipe name and the same arguments in the remote
working copy over ssh. The remote command MUST be parsed by bash whatever the remote
login shell is. Output MUST stream back and the remote exit status MUST become the local
exit status.

#### Scenario: Delegated run

- **WHEN** a contributor on the workstation runs `just setup-server` with `OSS_PLATFORM_SERVER=u-server`
- **THEN** the working tree is synced to `~/oss-platform` on `u-server`
- **AND** `just setup-server` runs there and its report names the host `u-server`

#### Scenario: Arguments and exit status survive

- **WHEN** a delegated server recipe is called with the arguments `a b` (one argument) and `=x`, and the remote run exits with status 3
- **THEN** the remote recipe receives both arguments unchanged, as two arguments, even though the server's login shell is zsh
- **AND** the local `just` exits with status 3

#### Scenario: Workstation values stay local

- **WHEN** a contributor with `GH_TOKEN` and `.env` values set delegates a server recipe
- **THEN** the remote command line carries the remote directory name, the recipe name, its arguments and fixed text from `scripts/on-server.sh`
- **AND** it contains no other value taken from the workstation's environment or `.env`

### Requirement: Server recipes run in place where the platform lives

A server recipe SHALL run on the current machine, without ssh or sync, when the run is
already delegated, when `OSS_PLATFORM_SERVER` is empty or `local`, or when the machine's
short host name equals the host part of `OSS_PLATFORM_SERVER`. No other variable, `CI`
included, MUST change where a recipe runs. Every workflow that runs jobs on a runner MUST
set `OSS_PLATFORM_SERVER` to `local`.

#### Scenario: Typed on the server

- **WHEN** a contributor logged in to `u-server` runs `just setup-server` in `~/oss-platform`
- **THEN** the recipe runs locally and no ssh or rsync process starts

#### Scenario: Single-machine set-up

- **WHEN** `.env` sets `OSS_PLATFORM_SERVER=local` and a contributor runs a server recipe
- **THEN** the recipe runs on that machine

#### Scenario: CI set to run in place

- **WHEN** a server recipe runs in a GitHub Actions job of `ci.yml`
- **THEN** it runs on the runner because the workflow sets `OSS_PLATFORM_SERVER: local`, and no ssh connection is attempted

#### Scenario: CI variable on the workstation

- **WHEN** a contributor's shell on the workstation exports `CI=true` and runs `just setup-server`
- **THEN** the recipe still delegates to the server

### Requirement: Server recipe implementations

A server recipe SHALL name its implementation in one of two ways: by convention, where
`scripts/on-server.sh` runs `scripts/<recipe>.sh` or else the single match of
`scripts/*/<recipe>.sh`, or explicitly, with `--run <command> [fixed arguments] --` before
the recipe arguments. A missing, ambiguous or non-executable implementation MUST fail
before anything is synced.

#### Scenario: Script in a capability folder

- **WHEN** the server recipe `create-cluster` has no `scripts/create-cluster.sh` and exactly one `scripts/foundation/create-cluster.sh`
- **THEN** `scripts/on-server.sh` runs `scripts/foundation/create-cluster.sh` with the recipe's arguments

#### Scenario: Ambiguous implementation

- **WHEN** both `scripts/a/show-state.sh` and `scripts/b/show-state.sh` exist for the server recipe `show-state`
- **THEN** the recipe fails before syncing and names both files

#### Scenario: Explicit command

- **WHEN** a server recipe's body is `@scripts/on-server.sh {{ recipe_name() }} --run scripts/foundation/probe.sh up -- "$@"`
- **THEN** on the server it runs `scripts/foundation/probe.sh up` followed by the recipe's arguments

### Requirement: Server runs are serialised

At most one server recipe SHALL run at a time on a server, whether it was delegated from
any workstation or typed on the server. A sync MUST wait while a server recipe is
running, so a running recipe never has its working copy replaced. Nested recipe calls
inside a running server recipe MUST NOT wait for themselves. A run that cannot get the
lock within 900 seconds MUST exit with status 75 and say that another server recipe is
running.

#### Scenario: Interrupted agent

- **WHEN** an agent's delegated recipe loses its ssh connection while the remote recipe keeps running, and a second delegation starts
- **THEN** the second delegation waits before syncing until the first recipe finishes
- **AND** if the first is still running after 900 seconds it exits 75 naming the host, and the remote working copy is unchanged

#### Scenario: Nested call

- **WHEN** a running server recipe calls `just` with another server recipe
- **THEN** the nested recipe runs at once without waiting for the lock

### Requirement: Sync honours ignore rules

Syncing to the server SHALL copy the working tree to the remote working copy while
excluding `.git`, every path the repository's `.gitignore` files ignore, and every path
ignored by the contributor's global git excludes file or the repository's `info/exclude`.
Files deleted locally MUST be deleted remotely, and ignored files that already exist
remotely MUST be kept, on the first sync too.

#### Scenario: Local settings never leave the workstation

- **WHEN** the workstation has a `.env` file and a contributor runs `just sync-server`
- **THEN** no `.env` file is created or changed on the server

#### Scenario: Globally ignored file

- **WHEN** the contributor's global git excludes file ignores `.claude/settings.local.json` and that file exists in the working tree
- **THEN** `just sync-server` does not copy it to the server

#### Scenario: Nested worktree

- **WHEN** an agent worktree exists under `.claude/worktrees/` inside the checkout
- **THEN** `just sync-server` copies nothing under `.claude/worktrees/`

#### Scenario: Deleted files follow, server state stays

- **WHEN** a tracked file is deleted locally and `tools/.venv/` exists on the server
- **THEN** after the next sync the file is gone on the server and `tools/.venv/` is still there

### Requirement: Ignore files the sync can honour

The repository's `.gitignore` files SHALL NOT use negation patterns, because the sync
cannot honour them, and MUST list local settings, tool links, agent and editor state, and
nested worktrees (`.env`, `.tools/`, `.claude/settings.local.json`, `.claude/worktrees/`
and `.worktrees/` among them).

#### Scenario: Agent state ignored

- **WHEN** `.claude/settings.local.json` and `.claude/worktrees/x/README.md` exist in a fresh checkout with no global excludes file
- **THEN** `git status --ignored --short` lists both as ignored

#### Scenario: Negation pattern rejected

- **WHEN** a contributor adds a line starting with `!` to `.gitignore`
- **THEN** `just check-lint` fails and explains that the sync cannot honour negations

### Requirement: Unreachable server fails clearly

When delegation is needed and the server cannot be reached over ssh in batch mode, the
recipe SHALL exit non-zero before syncing anything, with a message that names the host
and explains how to run here instead (`OSS_PLATFORM_SERVER=local`) or choose another host.

#### Scenario: Unknown host

- **WHEN** `OSS_PLATFORM_SERVER` names a host that does not resolve and a contributor runs `just setup-server`
- **THEN** the command exits non-zero within the connection timeout
- **AND** the message names the host and `OSS_PLATFORM_SERVER=local`

### Requirement: One versions file

Every version pin in the repository SHALL live in `versions.env`. The only exceptions MUST
be GitHub Actions and reusable-workflow commit SHAs and runner labels in `.github/`,
Python packages pinned in a uv project's `pyproject.toml` and locked in its `uv.lock`, and
application release manifests under `releases/`. The header of `versions.env` MUST name
these exceptions.

#### Scenario: Bumping a tool

- **WHEN** a contributor changes a tool's version and checksum lines in `versions.env` and runs `just install-tools`
- **THEN** the new version is downloaded, verified and used by every recipe, with no other file edited

#### Scenario: Unpinned action

- **WHEN** a workflow references a third-party action by tag or branch instead of a 40-character commit SHA
- **THEN** `just check-lint` fails and names the file and the reference

### Requirement: Versions file format

`versions.env` SHALL hold only `KEY=value` lines, comment lines and blank lines, with
each key at most once. SHA-256 values MUST be 64 lower-case hex digits and commit values
40. Platform suffixes MUST be spelt `LINUX_AMD64` and `LINUX_ARM64`. `just check-lint`
MUST enforce this format and the tool pin rules.

#### Scenario: Duplicate key

- **WHEN** a change adds a second `UV_VERSION` line to `versions.env`
- **THEN** `just check-lint` fails and names the key and both line numbers

#### Scenario: Malformed checksum

- **WHEN** a `*_SHA256_LINUX_AMD64` value has 63 characters or upper-case letters
- **THEN** `just check-lint` fails and names the key

### Requirement: Tool pins

A tool's keys SHALL start with its command name in upper case with `-` replaced by `_`.
Each tool in a tool group MUST have `<TOOL>_VERSION` (with or without a leading `v`) or
`<TOOL>_VERSION_KEY` naming another version key it shares. It MUST also have
`<TOOL>_SHA256_LINUX_AMD64`, `<TOOL>_SHA256_ANY`, or, when fetched from git,
`<TOOL>_COMMIT`, and MUST have a row in the installer's table.

#### Scenario: Missing checksum key

- **WHEN** a tool `k3d` is in `TOOLS_SERVER` with `K3D_VERSION` but no checksum key
- **THEN** `just check-lint` fails and names `K3D_SHA256_LINUX_AMD64` as the expected key

#### Scenario: Shared version

- **WHEN** `GATOR_VERSION_KEY=GATEKEEPER_VERSION`, `GATEKEEPER_VERSION=3.23.1` and `GATOR_SHA256_LINUX_AMD64` are set, and `gator` is in a tool group and has an installer row
- **THEN** `just check-lint` accepts it and the installer downloads gator 3.23.1

### Requirement: Tool groups and server readiness

`versions.env` SHALL define the tool groups `TOOLS_CHECK` (the tools `just check` and CI
need) and `TOOLS_SERVER` (the tools server recipes need). `just install-tools` MUST
install `TOOLS_CHECK` wherever it runs. `just setup-server` MUST install `TOOLS_SERVER` on
the server and link each command into `~/.local/bin` there, never replacing a file the
installer did not create. A further group MAY be added only together with a recipe that
installs it.

#### Scenario: New server tool

- **WHEN** a change adds a tool to `TOOLS_SERVER` with its pins and runs `just setup-server` from the workstation
- **THEN** the tool is installed on the server and linked into `~/.local/bin`
- **AND** an interactive shell on the server resolves the command from `~/.local/bin`

#### Scenario: Existing personal binary

- **WHEN** `~/.local/bin/just` on the server is a regular file the installer did not create and `just setup-server` runs
- **THEN** that file is left unchanged and the report says it was kept

### Requirement: Checksum-verified tool installation

The installer SHALL download each pinned tool of the requested groups, verify the
download against its SHA-256 in `versions.env` (or, for a tool fetched from git, verify the
checked-out commit against `<TOOL>_COMMIT`) before unpacking or using it, and install it
under the user's home without sudo. A mismatch MUST abort with an error naming the tool,
the expected and the actual value, and MUST leave nothing installed or linked.

#### Scenario: Matching checksum

- **WHEN** a contributor runs `just install-tools` on Linux x86-64 with network access
- **THEN** each tool in `TOOLS_CHECK` is installed in the shared tool store and linked into the checkout's `.tools/bin`

#### Scenario: Tampered download

- **WHEN** a downloaded archive's SHA-256 differs from `versions.env`
- **THEN** the command exits non-zero naming the tool and both checksums
- **AND** no file for that version is left in the tool store or linked

#### Scenario: Moved tag for a git-pinned tool

- **WHEN** the tag of a git-pinned tool resolves to a commit other than `<TOOL>_COMMIT`
- **THEN** the command exits non-zero naming the tool and both commits, and nothing is installed

#### Scenario: Unsupported platform

- **WHEN** the installer runs on a platform with no checksum in `versions.env`
- **THEN** it exits non-zero and names the missing `versions.env` key

### Requirement: Idempotent and concurrent-safe installation

Re-running the installation with unchanged pins SHALL download nothing and MUST still
refresh the checkout's links. Concurrent installations on one machine MUST be serialised,
MUST never leave a nested or partial tool directory, and MUST never delete a version that
another checkout may use.

#### Scenario: Second run

- **WHEN** `just install-tools` runs twice with the same `versions.env`
- **THEN** the second run downloads nothing, reports every tool as up to date and re-creates any missing link

#### Scenario: Two installs at once

- **WHEN** two checkouts on one machine install the same new tool version at the same time
- **THEN** the store holds exactly one complete directory for that version and both checkouts link to it

### Requirement: Recipes use the pinned tools

Recipes SHALL resolve tools from the checkout's `.tools/bin` before any other directory on
`PATH`, so that a recipe uses the version in that checkout's `versions.env` even when
another version is installed on the machine or pinned by another checkout.

#### Scenario: Older system copy

- **WHEN** an older ShellCheck is installed system-wide and the pinned one is installed
- **THEN** `just check-lint` runs the pinned ShellCheck

#### Scenario: Two worktrees with different pins

- **WHEN** two worktrees pin different versions of the same tool and both have run `just install-tools`
- **THEN** each worktree's recipes run the version its own `versions.env` pins

### Requirement: Offline checks

`just check` SHALL run every offline check: `check-lint` and `check-tests`, plus checks
later changes add. It MUST need no cluster, no server and no GitHub credentials once the
pinned tools are installed, and MUST exit non-zero if any check fails.

#### Scenario: Clean tree

- **WHEN** a contributor runs `just check` on an unmodified checkout after `just install-tools`
- **THEN** every check passes and the command exits with status 0

#### Scenario: Failing unit test

- **WHEN** a bats test anywhere under `tests/` fails
- **THEN** `just check-tests` and `just check` exit non-zero and name the failing test

### Requirement: Lint coverage

`just check-lint` SHALL run every linter even after one fails, print a pass or fail line
per linter, and exit non-zero if any failed. It MUST cover shell scripts, YAML, workflows,
the Dependabot config, the versions file, justfile format and conventions, pinned actions,
JSON, a test for every shell script, relative links, recipe names and required headings in
docs, the ADR index, and `openspec validate --all --strict`.

#### Scenario: Several defects at once

- **WHEN** a shell script has a ShellCheck warning and a workflow has an actionlint error
- **THEN** `just check-lint` reports both linters as failed in one run and exits non-zero

#### Scenario: Invalid OpenSpec change

- **WHEN** a change under `openspec/changes/` has a requirement without a scenario
- **THEN** `just check-lint` fails on the OpenSpec step

#### Scenario: Stale documentation

- **WHEN** `README.md` links a relative path that does not exist or shows `just` with a recipe that does not exist
- **THEN** `just check-lint` fails and names the file and the link or recipe

#### Scenario: Script without a test

- **WHEN** a contributor adds `scripts/foundation/probe.sh` with no `tests/foundation/probe.bats` and no bats file that declares it covers that script
- **THEN** `just check-lint` fails and names the script

### Requirement: Continuous integration

A CI workflow SHALL run on every pull request and every push to `main`, call only just
recipes, and report one check named `Result` that passes only when every other job of the
workflow succeeded. The only exceptions MUST be the step that installs just from
`versions.env` before any recipe can run, and the inline shell of the `Result` gate.

#### Scenario: Failing pull request

- **WHEN** a pull request makes `just check` fail
- **THEN** the `Result` check on that pull request fails

#### Scenario: Passing pull request

- **WHEN** a pull request keeps `just check` green
- **THEN** the `Result` check passes

### Requirement: Shared security workflow

Every pull request and every push to `main` SHALL run the shared security workflow
`security.yml` of `u-ways/oss-security-workflows`, called from
`.github/workflows/security.yml` and pinned by commit SHA with a version comment. Its
`Security / Result` check MUST be required on `main` alongside `Result`.

#### Scenario: Secret in a pull request

- **WHEN** a pull request adds a file holding a fake credential that the shared workflow's secret scanner detects
- **THEN** the `Security / Result` check on that pull request fails and the pull request cannot be merged

#### Scenario: Required checks

- **WHEN** `just diff-rulesets` compares the `main` ruleset on GitHub with its file
- **THEN** both `Result` and `Security / Result` are required checks and the command exits 0

### Requirement: Least-privilege workflows

Every workflow SHALL set empty default permissions, and each job MUST grant only the
permissions it needs, each with a comment saying why. A job that runs on a runner MUST set
a timeout and MUST use one of the runner labels listed in `.github/actionlint.yaml`, none of
which ends in `-latest`. A job that calls a reusable workflow MUST pin it by a 40-character
commit SHA with a version comment and MUST set its permissions explicitly. Checkout MUST
NOT persist credentials.

#### Scenario: Reviewing a workflow

- **WHEN** `just check-lint` inspects `.github/workflows/`
- **THEN** it fails for any workflow without top-level `permissions: {}`, any runner job without `timeout-minutes`, any permission without a comment, or any `runs-on` label not listed in `.github/actionlint.yaml`

#### Scenario: Unknown runner label

- **WHEN** a job uses `runs-on: ubuntu-24.04` and that label is not listed in `.github/actionlint.yaml`
- **THEN** `just check-lint` fails and names the job and the label

#### Scenario: Reusable workflow caller

- **WHEN** a job calls a reusable workflow pinned by commit SHA with a version comment and explicit permissions, and sets no `timeout-minutes` or `runs-on`
- **THEN** `just check-lint` accepts it

### Requirement: Rulesets as code

Repository rulesets SHALL be defined as JSON files in `.github/rulesets/`, with names
starting `Managed: `. `just apply-rulesets` MUST create each missing ruleset, update each
existing one by name, and never change or delete a ruleset whose name lacks the prefix.
Applying twice MUST leave the same result.

#### Scenario: First and second apply

- **WHEN** an admin runs `just apply-rulesets` twice on a repository with no managed rulesets
- **THEN** the first run creates them and the second reports them as updated with no change in content

#### Scenario: Hand-made ruleset

- **WHEN** the repository also has a ruleset named `Experiment`
- **THEN** `just apply-rulesets` leaves it untouched

### Requirement: Ruleset drift and bypasses are visible

`just diff-rulesets` SHALL compare each managed ruleset on GitHub with its file, field by
field for the fields the file sets, and list every rule bypass recorded on `main` in the
last week. It MUST print every difference and bypass, and exit non-zero when any exists
or a managed ruleset is missing.

#### Scenario: Setting changed in the web UI

- **WHEN** someone turns off required signatures on the managed `main` ruleset in the web UI
- **THEN** `just diff-rulesets` prints that rule as missing on GitHub and exits non-zero

#### Scenario: Bypass recorded

- **WHEN** GitHub's rule suites for `refs/heads/main` include a result `bypass` in the last week
- **THEN** `just diff-rulesets` prints the actor, the time and the commit of each bypass and exits non-zero

### Requirement: Protected main branch

Changes SHALL reach `main` only through pull requests that are squash-merged, keep a
linear history, carry signed commits and have passing required checks, with no approving
review required. Deleting or force-pushing `main` MUST be blocked, and only the
repository admin MAY bypass, and only through a pull request.

#### Scenario: Direct push

- **WHEN** anyone, the admin included, pushes a commit straight to `main`
- **THEN** GitHub rejects the push

#### Scenario: Merging a green pull request

- **WHEN** a pull request with signed commits has passing required checks
- **THEN** it can be merged only by squash and without an approving review

### Requirement: Merges go through a checked recipe

Pull requests SHALL be merged only with `just merge-pr <number>`. The recipe MUST refuse,
without asking GitHub to merge, unless the pull request is open and not a draft, every
required check that GitHub reports for `main` has a successful check run on the pull
request's head commit, and no other check run on that commit failed. It MUST then request
a squash merge with auto-merge, bound to that head commit, so GitHub enforces the rules at
merge time.

#### Scenario: Red required check

- **WHEN** `just merge-pr 12` runs and the `Result` check run on the head commit of pull request 12 concluded `failure`
- **THEN** the command exits non-zero naming `Result` and the commit, and makes no merge request

#### Scenario: Green pull request

- **WHEN** every required check on the head commit succeeded
- **THEN** the command runs `gh pr merge 12 --squash --auto --match-head-commit <head sha>`

#### Scenario: Head moved

- **WHEN** a new commit is pushed to the pull request after the checks were read
- **THEN** GitHub refuses the merge because the head no longer matches, and nothing is merged

### Requirement: Immutable releases

Published releases SHALL be immutable: the repository MUST have GitHub's immutable
releases enabled, and the managed tag ruleset MUST block updating and deleting `v*` tags
for everyone except the repository admin.

#### Scenario: Tag ruleset active

- **WHEN** `just diff-rulesets` runs after `just apply-rulesets`
- **THEN** the `Managed: release tags` ruleset is reported active on `refs/tags/v*` with the rules `deletion`, `non_fast_forward` and `update`, and the command exits 0

#### Scenario: Published release

- **WHEN** an admin runs `just publish-release`
- **THEN** reading that release from the GitHub API reports `immutable` as `true`

### Requirement: Repository settings as code

`just apply-repo-settings` SHALL apply the settings in `.github/repository.json`: squash
merge only with the pull request title and body as the commit message, auto-merge
allowed, branches deleted after merge, read-only default workflow token, secret scanning
with push protection, Dependabot alerts and security updates, immutable releases,
description, topics, and the `dependencies` label that Dependabot and the release notes
use.

#### Scenario: Merge buttons

- **WHEN** an admin runs `just apply-repo-settings`
- **THEN** the repository allows squash merges only and deletes head branches after merge

#### Scenario: Immutable releases switched on

- **WHEN** an admin runs `just apply-repo-settings`
- **THEN** `GET repos/<owner>/<repo>/immutable-releases` reports `enabled` as `true`

### Requirement: Pull request template

Every new pull request description SHALL start from a template with the headings
`What 💡`, `Why 🤔`, `How 📖` and `Test 🧪`, each with a short prompt, followed by a
checklist of three items: `just check` passes locally, tests prove the change or none are
needed, and the OpenSpec change is updated with no secrets, private references or tool
attribution.

#### Scenario: Opening a pull request

- **WHEN** a contributor opens a pull request on GitHub
- **THEN** the description is pre-filled with the four headings and the three checklist items

### Requirement: Automated dependency updates

Dependabot SHALL be configured for GitHub Actions and for every uv project in the
repository, each weekly with a 7-day cooldown, labelled `dependencies`, with Conventional
Commit prefixes. `just check-lint` MUST validate the configuration against the Dependabot
schema and MUST fail when a tracked `uv.lock` has no matching `uv` entry.

#### Scenario: Valid configuration

- **WHEN** `just check-lint` validates `.github/dependabot.yml`
- **THEN** it passes the schema and lists the `github-actions` and `uv` ecosystems with weekly schedules, a 7-day cooldown, the `dependencies` label and Conventional Commit prefixes

#### Scenario: New uv project

- **WHEN** a change adds `cli/uv.lock` without a Dependabot `uv` entry for `/cli`
- **THEN** `just check-lint` fails and names the directory

### Requirement: Release versioning

The next release version SHALL be computed from the major version in `.project-version`
and the existing `v<major>.<minor>.<patch>` tags: no tag for that major gives
`v<major>.0.0` (or `v0.1.0` when the major is 0); otherwise the minor of the highest tag
increases by one and the patch resets to 0.

#### Scenario: First release

- **WHEN** `.project-version` is `0` and no tag exists
- **THEN** the next version is `v0.1.0`

#### Scenario: Next minor

- **WHEN** `.project-version` is `0` and the highest tag is `v0.3.2`
- **THEN** the next version is `v0.4.0`

#### Scenario: New major

- **WHEN** `.project-version` is `1` and the highest tag is `v0.9.0`
- **THEN** the next version is `v1.0.0`

### Requirement: Draft and publish releases

Every push to `main` SHALL replace any draft release with one draft for the next
version, targeting the pushed commit, with generated notes grouped into dependency
updates and other changes. Publishing the draft MUST create its tag on that commit.

#### Scenario: Two merges in a row

- **WHEN** two pull requests are merged to `main` one after the other
- **THEN** exactly one draft release exists, for the next version, targeting the second merge commit

#### Scenario: Publishing

- **WHEN** an admin runs `just publish-release`
- **THEN** the draft becomes the latest release and the tag `vX.Y.Z` points at its target commit

### Requirement: Agent and contributor rules

`AGENTS.md` SHALL state the binding rules for agents and humans under the headings "Where
the truth lives" and "Binding rules": where each kind of truth lives, just as the only
command surface, specs through OpenSpec, every pin in `versions.env`, merges only through
`just merge-pr`, no secrets in git, independence from any employer or private material,
and no tool attribution. `CLAUDE.md` MUST contain only the line `@AGENTS.md`.

#### Scenario: Agent files checked

- **WHEN** `just check` runs
- **THEN** it fails unless `CLAUDE.md` is exactly `@AGENTS.md` and `AGENTS.md` has the headings "Where the truth lives" and "Binding rules" with every relative link resolving

### Requirement: Spec-driven changes

Every change to platform behaviour SHALL be described by an OpenSpec change under
`openspec/changes/<id>/` with proposal, delta specs, design and tasks, MUST validate with
`--strict` in CI, and MUST be archived into `openspec/specs/` in the pull request that
implements it.

#### Scenario: Implementation pull request

- **WHEN** the pull request that implements a change is ready to merge
- **THEN** it contains the archive commit that moves the change into `openspec/changes/archive/` and updates `openspec/specs/`

### Requirement: README as the entry point

`README.md` SHALL give a one-paragraph pitch, a Quick start whose commands are existing
recipes, an annotated Layout tree, the roadmap of OpenSpec changes, and links to
`docs/masterplan.drawio`, its exported images and `docs/capstone.md`. A roadmap row MUST
read Done exactly when its change has been archived, and Planned otherwise.

#### Scenario: New reader

- **WHEN** a reader opens the repository on GitHub
- **THEN** the README shows the masterplan image and links to its source and to `docs/capstone.md`, and every relative link resolves

#### Scenario: Roadmap out of step

- **WHEN** `openspec/changes/archive/` holds a folder for `add-platform-foundation` and its README roadmap row reads Planned
- **THEN** `just check-lint` fails and names the row

### Requirement: Architecture decision records

Decisions SHALL be recorded in `docs/adr/NNN-kebab-title.md` using the template in
`000-template.md`, each with a header table (Status, Date, Owner, Deciders, Ticket) and
the sections Problem statement, Decision, Reasons, Consequences and Related documents.
`docs/adr/README.md` MUST list every ADR with its status.

#### Scenario: ADR missing from the index

- **WHEN** a contributor adds `docs/adr/004-example.md` without listing it in `docs/adr/README.md`
- **THEN** `just check-lint` fails and names the file

#### Scenario: Founding decisions

- **WHEN** this change is merged
- **THEN** ADRs 001 (OpenChoreo), 002 (OpenSpec) and 003 (just) exist with status Accepted

### Requirement: Capstone coverage document

`docs/capstone.md` SHALL list capstone items, each in a table row with a unique stable
ID and the change or changes that deliver it. A delivering change MUST be either a change
folder of this repository (in flight or archived) or another repository written as
`owner/repo`. Which items the document lists, and their proof, belong to the
`capstone-demo` capability.

#### Scenario: Duplicate ID

- **WHEN** two rows of `docs/capstone.md` have the ID `M8-3`
- **THEN** `just check-lint` fails and names the ID

#### Scenario: Unknown delivering change

- **WHEN** a row names `add-traffic-split` and no folder for that change exists under `openspec/changes/` or its archive
- **THEN** `just check-lint` fails and names the row and the change

### Requirement: Contract for later changes

Later changes SHALL extend the skeleton through its extension points and MUST NOT
restructure it. The extension points are tool pins with an installer row and a group
entry, `just/<capability>.just`, `scripts/<capability>/` with `tests/<capability>/`,
`check-<noun>` recipes in `check`, jobs in the `needs` of the `Result` gate, and the
helpers in `scripts/lib/`, which are extended rather than redefined.

#### Scenario: New tool

- **WHEN** a change adds a tool's pins, its installer table row and its name to `TOOLS_CHECK`
- **THEN** `just install-tools` installs it, CI uses it, and no workflow file changes

#### Scenario: New server recipe

- **WHEN** a change adds a `server` recipe to `just/<capability>.just` with its script under `scripts/<capability>/`
- **THEN** the recipe delegates to the server without any edit to `scripts/on-server.sh`

#### Scenario: New offline check

- **WHEN** a change adds `check-policies` to the dependencies of `check`
- **THEN** CI runs it through `just check` with no workflow edit, and a failure turns `Result` red

#### Scenario: New CI job

- **WHEN** a change adds a job to `ci.yml` and to the `needs` of `result`
- **THEN** a failure of that job makes `Result` fail with no ruleset change
