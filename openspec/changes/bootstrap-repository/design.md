# Design

## Context

See `proposal.md` for why. The facts below shape how; each was checked on 2026-12-01.

- **Repository.** `u-ways/oss-platform` is public and user-owned, default branch `main`,
  one commit (`LICENSE`, MIT). The working tree also holds `openspec/` (config plus the
  in-flight changes) and the masterplan, drawn separately: `docs/masterplan.drawio` with
  three pages ("1 Golden path", "2 Platform by plane", "3 Build roadmap") exported as
  `docs/masterplan-1-golden-path.png`, `docs/masterplan-2-platform-by-plane.png` and
  `docs/masterplan-3-build-roadmap.png`. GitHub settings are the defaults: no rulesets,
  merge commits and rebase merges allowed, auto-merge off, branches kept after merge,
  secret scanning off, immutable releases off
  (`GET repos/u-ways/oss-platform/immutable-releases` returns
  `{"enabled":false,"enforced_by_owner":false}`). The default workflow token is already
  read-only.
- **Workstation.** Linux x86-64 with just 1.56.0, uv 0.12.6, docker, gh 2.102.0, node 24,
  rsync 3.4.1, flock, jq, zsh and draw.io Desktop (`/usr/bin/drawio`), in a desktop
  session (`DISPLAY` set). There is no kubectl, helm, yq or `xvfb-run`. `~/.local/bin`
  already holds the owner's own copies of just, uv, actionlint, yamllint and openspec, so
  the installer must not overwrite them. git has no `core.excludesFile` set, so git
  reads the default global excludes file `~/.config/git/ignore`, which ignores
  `**/.claude/settings.local.json`. The global git config signs every commit
  (`commit.gpgsign=true`, `gpg.format=ssh`).
- **Server** (`ssh u-server`, host name `u-server`). Ubuntu 26.04, kernel 7.0, x86-64,
  zsh login shell, bash 5.3, docker 29.9.2 with cgroup v2, `/sys/kernel/btf/vmlinux`
  present, python 3.14, node 24, rsync 3.4.1, flock, xz, curl, sha256sum, kubectl, helm,
  yq 4.54.1 and jq. There is no just, k3d, shellcheck or openspec, and `~/.local/bin` is
  empty but on the interactive PATH (through `.zshrc`). A non-interactive ssh command gets
  `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games:/snap/bin`,
  so `~/.local/bin` is not on it. There is no sudo for automation and `~/oss-platform`
  does not exist yet.
- **Remote quoting.** sshd hands the command string to the login shell, here zsh. zsh
  expands a word that starts with `=` (`ssh u-server 'echo =foo'` fails with
  `zsh:1: foo not found`), and bash's `printf %q =foo` leaves it as `=foo`. Wrapping the
  whole script as one word, `bash -c <printf %q of the script>`, delivered the arguments
  `=foo`, `a b`, `$HOME`, `it's`, `*`, `~x`, `#c` and a newline unchanged to bash on the
  server, and exit status 3 came back as 3. ssh reads stdin unless given `-n`, which
  matters for preflight calls inside scripts.
- **CI runners.** The `ubuntu-26.04` image is generally available and is what
  `ubuntu-latest` points to. It ships Python 3.14.4, jq 1.8.1, yq 4.54.3, bash 5.3, rsync,
  xz and gh.
- **actionlint 1.7.12** (pinned, and the latest release) does not know the `ubuntu-26.04`
  label: it reports `label "ubuntu-26.04" is unknown ... [runner-label]`. Listing the label
  under `self-hosted-runner.labels` in `.github/actionlint.yaml` makes it pass. It also
  rejects `timeout-minutes` and `runs-on` on a job that calls a reusable workflow. Both
  were reproduced on this date.
- **just.** `recipe_name()` exists from 1.53.0. `[group]`, `[positional-arguments]`,
  `import`, `--dump --dump-format json` and `--fmt --check` are stable. With
  `set dotenv-load`, `env()` sees `.env` values, and the file is searched for in the
  working directory and its ancestors. `just --fmt --check` checks only the root file,
  but `just --fmt --check --justfile just/x.just` checks an imported file on its own (exit
  1 when it is badly formatted, even when it uses a variable defined in the root). The
  dump lists imported recipes, and a recipe with two groups shows two `{"group": …}`
  attributes. All of this was tried with just 1.56.0.
- **rsync.** A spike (rsync 3.4.1, local to local) showed that
  `--filter=':- .gitignore'` with plain `--delete` deletes ignored files on the receiver
  during the first sync, because the receiver has no `.gitignore` yet. With
  `--delete-after`, the receiver reads the `.gitignore` files it has just received, so
  ignored remote paths (`.venv/`, `.tools/`) survive while deleted tracked files go.
  rsync reads only the `.gitignore` files it is told to, not git's global excludes file
  or `.git/info/exclude`.
- **bats-core.** v1.14.0 publishes no release assets. Its annotated tag points at commit
  `eb7f42f8d608ac693d7a4b67474f6714ea68cfc5`. GitHub's documentation on source code
  archives says that for branches and tags "future downloads of an archive may have
  different contents", so an archive checksum is not a stable pin.
- **gh 2.102.0.** `gh pr merge --auto` merges at once when GitHub reports the pull request
  as `CLEAN`, `HAS_HOOKS` or `UNSTABLE`, and otherwise enables auto-merge
  (`isImmediatelyMergeable` in `pkg/cmd/pr/merge/merge.go`). `--match-head-commit <sha>`
  makes GitHub refuse the merge if the head has moved.
- **GitHub REST.** "Enable immutable releases" is `PUT /repos/{owner}/{repo}/immutable-releases`
  in the repositories reference, and release objects carry an `immutable` boolean
  (`gh api repos/cli/cli/releases/latest --jq .immutable` prints `true`). "List repository
  rule suites" (`GET /repos/{owner}/{repo}/rulesets/rule-suites`) filters by `ref`,
  `rule_suite_result` (`pass`, `fail`, `bypass`, `all`) and `time_period` (`hour`, `day`,
  `week`, `month`); it returns `[]` for this repository today. GitHub's ruleset
  documentation says that an actor with pull-request bypass can still merge a pull request
  past the rules.
- **draw.io CLI.** `--page-index` is 1-based. An index past the last page silently
  renders the last page with exit status 0, so the page count must come from the file.

## Goals / Non-Goals

**Goals:**

- One `justfile`, plus imported capability files, whose recipes work unchanged on the
  workstation, on the server and in CI.
- Every tool CI or the server needs comes from `versions.env`, is checksum-verified and
  installs without sudo, and concurrent checkouts never disturb each other's tools.
- `just check` is the complete offline gate, and CI runs exactly that, beside the shared
  security workflow.
- Branch protection, merge settings, merges and release immutability are reproducible
  from files and recipes.
- Later changes extend the skeleton by adding lines and files, never by restructuring
  it. The contract is a spec requirement, so it survives the archive (details in D17).

**Non-Goals:**

- Anything that needs the cluster. The `server` group ships with `setup-server`, which
  proves the delegation and installs the server tools. `add-platform-foundation` adds
  the cluster tools, the host checks (`verify-host`) and the cluster recipes.
- macOS, Windows and arm64 support. The installer fails clearly on them, and adding a
  checksum key and a URL mapping is all it takes to support another platform later.
- Caching tools in CI. The downloads are about 60 MB and take seconds.

## Decisions

### D1. Layout this change adds

```text
oss-platform/
├── .editorconfig            UTF-8, LF, final newline; 2 spaces, 4 in justfile and *.just
├── .env.example             local settings template (OSS_PLATFORM_SERVER …); copy to .env
├── .gitattributes           * text=auto eol=lf; *.png binary
├── .gitleaksignore          gitleaks fingerprints the Security workflow ignores, each with its reason (D18)
├── .gitignore               .env, kubeconfigs, .tools/, .render/, build/, .venv/, caches, editor and
│                            agent state (.claude/settings.local.json, .claude/worktrees/, .worktrees/,
│                            .idea/, .vscode/); no "!" lines
├── .project-version         0
├── .yamllint.yaml           yamllint rules (D9)
├── AGENTS.md                binding rules (D14)
├── CLAUDE.md                the single line @AGENTS.md
├── README.md                entry point (D15)
├── justfile                 the only command surface (D2); later changes import just/<capability>.just
├── versions.env             every pin (D5)
├── .github/
│   ├── PULL_REQUEST_TEMPLATE.md
│   ├── actionlint.yaml              allowed runner labels (D8)
│   ├── dependabot.yml
│   ├── licences-policy.yaml         grant policy the Security caller passes (D7, D18)
│   ├── release.yml                  release-note categories
│   ├── repository.json              repository settings as code (D11)
│   ├── rulesets/main.json           "Managed: main"
│   ├── rulesets/release-tags.json   "Managed: release tags"
│   └── workflows/{ci.yml,security.yml,draft-release.yml}
├── docs/
│   ├── RELEASING.md
│   ├── capstone.md          capstone coverage, seeded here (D16)
│   ├── masterplan.drawio + masterplan-{1-golden-path,2-platform-by-plane,3-build-roadmap}.png   (already drawn)
│   └── adr/{README.md,000-template.md,001-build-the-idp-on-openchoreo.md,
│            002-adopt-spec-driven-development-with-openspec.md,003-use-just-as-the-only-command-surface.md}
├── scripts/                 one script per recipe with logic, named after the recipe
│   ├── lib/common.sh        ROOT, log, warn, die, require_cmd, load_versions
│   ├── lib/report.sh        check, warn_check, report_exit (PASS/WARN/FAIL lines and summary)
│   ├── lib/delegate.sh      server_host, run_here, take_server_lock, sync_rsync_args
│   ├── install-tools.sh  on-server.sh  sync-server.sh  setup-server.sh
│   ├── check-lint.sh  check-versions.sh  check-justfile.sh  check-workflows.sh  check-docs.sh
│   ├── next-version.sh  draft-release.sh  publish-release.sh
│   ├── apply-rulesets.sh  diff-rulesets.sh  apply-repo-settings.sh  merge-pr.sh
│   └── export-diagrams.sh
├── tests/                   bats: tests/<path>.bats mirrors scripts/<path>.sh; helpers.bash; fixtures/
└── tools/                   Python tools the checks use: pyproject.toml + uv.lock (.venv ignored)
```

Every script starts `#!/usr/bin/env bash` and `set -euo pipefail`, sources
`scripts/lib/common.sh`, has a header comment listing its arguments, the environment it
reads and its exit codes, writes logs to stderr and results to stdout, and is executable.

The helper names are fixed here so later changes reuse them rather than define their own:

- `common.sh`:
  - `ROOT`, the repository root, found from `scripts/lib/common.sh`'s own location: it
    equals the git top level in a checkout and also works in the server's copy, which
    has no `.git`;
  - `log`, `warn` and `die [status] <message>`, all to stderr;
  - `require_cmd <cmd>…`;
  - `load_versions [KEY…]`, which sources `versions.env` with `set -a` and dies naming
    any listed key that is unset.
- `report.sh`, used by `check-lint.sh` and by every later `verify-<layer>` script:
  - `check <name> <command…>` and `warn_check <name> <command…>` run the command, record
    PASS, WARN or FAIL with the first line of its error output, and never stop the run;
  - `report_exit` prints `<passed> passed, <failed> failed` and returns 1 if anything
    failed.
- `delegate.sh`: the delegation helpers in D3 and D4.

### D2. The justfile skeleton

```just
# oss-platform: the only command surface. CI, docs and agents call these recipes.
# [server] recipes run where the platform lives: from a workstation they sync this tree
# to the server and run the same recipe there over ssh (scripts/on-server.sh, ADR 003).
# Capability recipes live in just/<capability>.just, imported below. No modules.

set shell := ["bash", "-euo", "pipefail", "-c"]
set dotenv-load

export OSS_PLATFORM_HOME := env("OSS_PLATFORM_HOME", env("XDG_DATA_HOME", home_directory() / ".local/share") / "oss-platform")
export PATH := (justfile_directory() / ".tools/bin") + ":" + env("PATH")
export OPENSPEC_TELEMETRY := "0"
export OPENSPEC_NO_UPDATE_CHECK := "1"

# Later changes add one line each here, for example: import "just/foundation.just"

# List the recipes
default:
    @just --list --unsorted

# Install the pinned tools that `just check` needs (checksum-verified, no sudo)
[group('tools')]
install-tools:
    scripts/install-tools.sh check
    uv sync --project tools --locked --quiet

# Run every offline check, exactly as CI does
[group('check')]
check: check-lint check-tests

# Lint scripts, YAML, workflows, versions, justfiles, JSON, docs and OpenSpec (optionally only some steps)
[group('check')]
[positional-arguments]
check-lint *steps:
    scripts/check-lint.sh "$@"

# Run every bats test under tests/
[group('check')]
check-tests:
    bats --recursive tests

# Rewrite the justfile and every imported *.just file in just's canonical format
[group('check')]
format-justfile:
    git ls-files -z -- justfile '*.just' | xargs -0 -r -n1 just --fmt --justfile

# Install the pinned server tools on the server and report the host and tools
[group('server')]
[positional-arguments]
setup-server *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Copy this working tree to the server (ignored files such as .env never leave)
[group('server')]
sync-server:
    scripts/sync-server.sh

# Create or update the managed rulesets on GitHub from .github/rulesets/
[group('github')]
apply-rulesets:
    scripts/apply-rulesets.sh

# Show drift between GitHub and .github/rulesets/, and any recent bypass on main (non-zero if either)
[group('github')]
diff-rulesets:
    scripts/diff-rulesets.sh

# Apply the merge, security, release and Actions settings in .github/repository.json
[group('github')]
apply-repo-settings:
    scripts/apply-repo-settings.sh

# Squash-merge a pull request once its required checks are green on its head commit
[group('github')]
[positional-arguments]
merge-pr number:
    scripts/merge-pr.sh "$@"

# Replace the draft release with one for the next version (CI runs this on main)
[group('release')]
draft-release:
    scripts/draft-release.sh

# Publish the current draft release, which creates its immutable vX.Y.Z tag
[group('release')]
publish-release:
    scripts/publish-release.sh

# Re-export every page of docs/*.drawio to PNG (needs draw.io Desktop)
[group('docs')]
export-diagrams:
    scripts/export-diagrams.sh
```

- **Tool links live in the checkout.** `PATH` starts with this checkout's `.tools/bin`
  (ignored by git), whose links point into the shared store (D6). Two worktrees with
  different pins therefore never relink each other's tools.
- **Groups say where a recipe runs.** `tools` and `check` run anywhere. A recipe with
  `server` among its groups runs on the server (D3). `github` and `release` need a GitHub
  login (workstation or CI). `docs` needs the workstation. Later changes may add groups
  (a capability group, or `workstation` for recipes that must stay on the workstation),
  and a recipe may carry several; only `server` changes where it runs.
- **Imports, not modules.** Capability recipes live in `just/<capability>.just`, brought
  in by one `import` line each. Recipe names stay flat (`just create-cluster`), which
  keeps `[verb]-[noun]` and "the same recipe on every machine". `mod` would turn names
  into `just foundation::create`, so `check-justfile` rejects it.
- **Naming.** Public recipes are `[verb]-[noun]` with lower-case kebab words; the
  aggregates `default`, `check` and `verify` (added by `add-capstone-demo`) are the only
  exceptions. `scripts/check-justfile.sh` reads `just --dump --dump-format json`, which
  includes imported recipes: `.recipes[name].doc`, `.attributes` (a list of
  `{"group": "…"}` objects and strings such as `"private"` or `"positional-arguments"`)
  and `.body`. It enforces the name, a description, at least one group and, for every
  recipe with a `server` group except `sync-server`, the server recipe shape (D3): a
  one-line body `@scripts/on-server.sh {{ recipe_name() }} …"$@"`, `[positional-arguments]`,
  and an implementation that resolves to exactly one executable file. It also fails on
  any `mod` line in a tracked justfile.
- **Version floor.** `recipe_name()` needs just ≥ 1.53, so the README states that
  floor. The pinned 1.59.0 is what CI and the server run.
- **Alternatives.** We rejected one justfile per machine because recipe names would
  drift between machines. We rejected modules for the reason above. We rejected one
  large root justfile because nine capabilities would edit the same file and conflict.

### D3. Where recipes run: delegation

`scripts/lib/delegate.sh` defines `run_here`, which is true when the first of these
holds:

1. `OSS_PLATFORM_ON_SERVER=1`: the run is already delegated.
2. `OSS_PLATFORM_SERVER` is empty or `local`, for single-machine set-ups and CI.
3. `hostname -s` equals the host part of `OSS_PLATFORM_SERVER` (any `user@` prefix and
   domain stripped), so a recipe typed on the server itself runs there.

No other variable decides. In particular `CI` does not: shells, tools and agent sandboxes
export `CI=true` for non-interactive behaviour, and on the workstation that would
quietly run server recipes locally. Instead `ci.yml` and `draft-release.yml` set
`OSS_PLATFORM_SERVER: local` in their top-level `env:`.

`OSS_PLATFORM_SERVER` defaults to `u-server` (`: "${OSS_PLATFORM_SERVER=u-server}"`), so
the owner's checkouts and worktrees delegate with no `.env`. Anyone else sets it in
`.env`. `OSS_PLATFORM_REMOTE_DIR` defaults to `oss-platform`, relative to the remote home.
`OSS_PLATFORM_LOCK_WAIT` (default 900) shortens how long the local locks wait; only the tests
set it. The remote preflight and `--rsync-path` keep a fixed 900, so no local value travels.

`scripts/on-server.sh <recipe> [--run <command> [<fixed-arg>…] --] [<recipe-arg>…]`:

1. Resolve the implementation, on both sides, so a typo fails before any sync:
   - with `--run`, the command and fixed arguments up to `--` (a command starting
     `scripts/` must be an executable file);
   - otherwise `scripts/<recipe>.sh`, else the single match of `scripts/*/<recipe>.sh`.
     No match or several matches dies and lists what it found.
2. If `run_here` holds:
   - unless `OSS_PLATFORM_LOCKED=1`, take the server lock: `mkdir -p
     ~/.local/state/oss-platform`, open fd 9 on `~/.local/state/oss-platform/server.lock`,
     `flock -E 75 -w 900 9`, and on timeout exit 75 with "another server recipe is still
     running on <host>";
   - export `OSS_PLATFORM_ON_SERVER=1 OSS_PLATFORM_LOCKED=1`, so nested `just` calls run
     at once without waiting for themselves;
   - `exec` the implementation with the fixed and recipe arguments. fd 9 stays open
     across `exec`, so the lock lasts for the whole run.
3. Otherwise take the workstation lock: fd 9 on
   `${XDG_RUNTIME_DIR:-/tmp}/oss-platform-<server>.lock`, `flock -E 75 -w 900 9`. This
   is a fast path that keeps two worktrees from syncing over each other.
4. Run `scripts/sync-server.sh`, which preflights, waits for the server lock and syncs
   (D4).
5. `exec ssh ${tty} -o BatchMode=yes "$server" "bash -c <quoted script>"`. `${tty}` is
   `-t` only when stdin and stdout are both terminals (agents and pipes get clean
   output). The script is built with bash's `printf '%q '` for the directory, recipe and
   arguments, then quoted once more as a whole with `printf '%q'`:

   ```bash
   # the script that bash runs on the server
   cd oss-platform && export OSS_PLATFORM_ON_SERVER=1 \
     PATH="$PWD/.tools/bin:$HOME/.local/bin:$PATH" \
     && scripts/install-tools.sh --quiet just && exec just setup-server 'a b' =x
   ```

   - The outer word starts with `bash`, so the login shell (zsh on the server) expands
     nothing in it and bash parses the script. This is what keeps an argument such as
     `=x` intact (Context, remote quoting).
   - `install-tools.sh --quiet just` bootstraps just on a fresh server and costs one
     stat call afterwards.
   - The PATH export fixes the non-interactive PATH noted in Context.
   - The remote `just` runs `on-server.sh` again, which takes the server lock through
     rule 1 and step 2.
   - Only the remote directory name, the recipe and its arguments travel. No
     workstation variable is placed in the command, so tokens and `.env` values stay
     local.

The exit status of ssh (the remote recipe's status, or 255 for ssh errors) becomes
`just`'s status. When an agent's command times out, ssh dies but, with no pty, the remote
recipe gets no hang-up and runs on until it finishes or next writes output (which then
fails with a broken pipe). While it runs it holds the server lock, so the next delegation
waits instead of re-syncing the tree under it. Recipes that change the cluster should
therefore be safe to re-run, which later changes' scripts already aim for.

`scripts/sync-server.sh` exits 0 with "already on the server" when `run_here` holds.
Otherwise it preflights with

```bash
ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$server" \
  'mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock true'
```

Status 255 dies with:

```text
cannot reach server '<host>' over ssh.
Set OSS_PLATFORM_SERVER=local in .env to run server recipes here, or set it to your ssh host.
```

Status 75 exits 75 with "another server recipe is still running on <host>; try again when
it finishes". Status 0 goes on to the rsync in D4.

- **Alternatives.** A remote Docker context or a kubeconfig tunnelled from the
  workstation would put cluster credentials and tool versions on the workstation, and
  long-running helm and k3d calls would depend on the link staying up. `git pull` on the
  server needs GitHub credentials there and cannot run uncommitted work. Configuration
  management (Ansible) is a second tool for what amounts to one rsync and one ssh.
  Keying CI on `GITHUB_ACTIONS=true` would work, but an explicit `local` in the workflow
  is easier to read and test.

### D4. Syncing the tree

```bash
rsync -az --delete-after \
  --rsync-path='mkdir -p ~/.local/state/oss-platform && flock -E 75 -w 900 ~/.local/state/oss-platform/server.lock rsync' \
  --exclude=/.git --exclude-from="$personal_excludes" --filter=':- .gitignore' \
  -e 'ssh -o BatchMode=yes' "$ROOT/" "$server:$remote_dir/"
```

- `:- .gitignore` merges every directory's `.gitignore` as exclude-only rules, `/.git`
  covers both a `.git` directory and a worktree's `.git` file, and `--delete-after` keeps
  ignored remote state (spike in Context).
- `$personal_excludes` is a temporary file built from git's global excludes file
  (`git config --path --get core.excludesFile`, or `${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore`
  when that is unset, as git does) and the repository's
  `git rev-parse --path-format=absolute --git-path info/exclude`, each only if it exists.
  Comment lines are dropped, and so are `!` lines, with a warning per line, because rsync
  cannot honour negations. These rules apply on both sides, so they also protect
  matching remote files from deletion.
- The repository's `.gitignore` lists agent and editor state and nested worktrees
  (`.claude/settings.local.json`, `.claude/worktrees/`, `.worktrees/`), so a checkout is
  safe to sync even on a machine without those personal excludes.
- `--rsync-path` makes the remote rsync wait for the server lock, so a sync can never
  replace the working copy under a running server recipe. rsync passes the string to the
  remote login shell, so `~` works in zsh as in bash.
- rsync treats a leading `!` as "clear the list", not as a negation, so `check-lint`
  rejects `!` lines in any `.gitignore`.
- The flags live in one function, `sync_rsync_args`, which `sync-server.sh` and the
  tests share. The tests run a real local-to-local rsync with those flags (a local copy
  ignores `--rsync-path`; the server spike in task 1.2 covers it).
- **Fallback, if the server spike shows a difference:** build the exclude list from
  `git ls-files --others --ignored --exclude-standard --directory` and pass it with
  `--exclude-from`, and add protect rules generated from the `.gitignore` files (a root
  line `p` becomes `--filter='P p'`; a line in `dir/.gitignore` becomes
  `--filter='P /dir/**/p'`, or `--filter='P /dir/p'` when it contains a slash), so the
  receiver never deletes ignored paths that exist only on the server.

### D5. versions.env

Each line is `KEY=value` or a comment on its own line, and bash sources the file with
`set -a`. A `# shellcheck shell=bash disable=SC2034` header lets ShellCheck lint it. just
does not load it; scripts do.

```bash
# shellcheck shell=bash disable=SC2034
# Every version pin in this repository: one KEY=value per line, each key once.
# Tool keys start with the command name in upper case, "-" written as "_":
#   <TOOL>_VERSION                as upstream tags it; a leading "v" is optional
#   <TOOL>_VERSION_KEY            instead of _VERSION: the version key this tool shares
#   <TOOL>_SHA256_LINUX_AMD64     SHA-256 of the download (also _LINUX_ARM64, or _ANY)
#   <TOOL>_COMMIT                 instead of a checksum, for a tool fetched from git
# Bump a version and its checksum or commit together; `just check-lint` checks the format.
# Pinned elsewhere, because their tools read them there:
#   - GitHub Actions and reusable workflows: commit SHA plus "# vX.Y.Z" in .github/workflows/;
#     runner labels there and in .github/actionlint.yaml
#   - Python packages: each uv project's pyproject.toml and uv.lock (tools/ here)
#   - Application releases: the manifests under releases/

# Tool groups: `just install-tools` installs TOOLS_CHECK, `just setup-server` TOOLS_SERVER
TOOLS_CHECK="just shellcheck actionlint yq openspec uv bats"
TOOLS_SERVER="just"

JUST_VERSION=1.59.0
JUST_SHA256_LINUX_AMD64=409044617b6f06517c1035e55ca38c8c856ff8b650e41bc2aa1ef82d5903a23e
SHELLCHECK_VERSION=v0.11.0
SHELLCHECK_SHA256_LINUX_AMD64=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198
ACTIONLINT_VERSION=v1.7.12
ACTIONLINT_SHA256_LINUX_AMD64=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
YQ_VERSION=v4.54.3
YQ_SHA256_LINUX_AMD64=129534601871538efe0ba4c5e62a34fb1d5f469bcb975c4fddeb467d82974973
OPENSPEC_VERSION=v2.2.0
OPENSPEC_SHA256_LINUX_AMD64=f91f0bc22ecd51279178bf91aaf6149ceba5b95dae9cc46f80f91fb14633e594
UV_VERSION=0.13.10
UV_SHA256_LINUX_AMD64=bf65ac1a0af10f92c522d91ac096c7c0a39657647b155577e7836c2cbbb4526c
BATS_VERSION=v1.14.0
BATS_COMMIT=eb7f42f8d608ac693d7a4b67474f6714ea68cfc5
```

Format choices, made to fit what later changes already write:

- **Platform suffix `LINUX_AMD64`.** Most upstream assets use `amd64`, and the later
  changes' keys use it. The installer maps `uname -m`: `x86_64` to `AMD64`,
  `aarch64`/`arm64` to `ARM64`, anything else dies naming the machine type.
- **Versions as upstream tags them.** `K3D_VERSION=v5.9.0` and `JUST_VERSION=1.59.0`
  are both valid. The installer strips a leading `v`, and each table row adds it back
  where the download URL needs it.
- **Shared versions.** A CLI that ships with a controller shares its version:
  `GATOR_VERSION_KEY=GATEKEEPER_VERSION` lets gator use `GATEKEEPER_VERSION` while keeping
  its own `GATOR_SHA256_LINUX_AMD64`.
- **Each tool is pinned once.** just, shellcheck, actionlint, yq, openspec, uv and bats
  are pinned here. A later change that needs one of them on the server adds its name to
  `TOOLS_SERVER` instead of pinning it again; `check-versions` rejects a second key.

Where each pin comes from:

- **just, actionlint, OpenSpec and uv:** the projects' published checksum files
  (`SHA256SUMS`, `actionlint_1.7.12_checksums.txt`, `SHA256SUMS`,
  `uv-x86_64-unknown-linux-gnu.tar.gz.sha256`).
- **yq:** the SHA-256 column of its `checksums` file, which matched the downloaded binary.
- **ShellCheck:** it publishes no checksums, so the value was computed from the release
  tarball, which is a release asset and does not change.
- **bats-core:** the commit its `v1.14.0` tag points at, which is content-addressed and
  independent of archive compression (Context).

**Alternatives.** We rejected a YAML versions file read with yq because bash scripts,
CI steps and humans all read `KEY=value` without extra tooling. We rejected
`.tool-versions` with a version manager (mise or asdf) because it adds a tool to every
machine and does not pin checksums for direct downloads. We rejected a SHA-256 of bats'
tag archive because GitHub does not promise stable archive bytes. Renovate's regex
managers could bump this file, but the Renovate app cannot be installed unattended, so
bumps are manual and reviewed.

### D6. Installing tools

`scripts/install-tools.sh [--quiet] [--link-user-bin] [--list] <group|tool>…` holds one
table row per tool. `${v}` is the version without a leading `v`:

| Tool | Kind | Source (linux amd64) | Member(s) → command |
| --- | --- | --- | --- |
| just | tar.gz | `https://github.com/casey/just/releases/download/${v}/just-${v}-x86_64-unknown-linux-musl.tar.gz` | `just` |
| shellcheck | tar.xz | `https://github.com/koalaman/shellcheck/releases/download/v${v}/shellcheck-v${v}.linux.x86_64.tar.xz` | `shellcheck-v${v}/shellcheck` |
| actionlint | tar.gz | `https://github.com/rhysd/actionlint/releases/download/v${v}/actionlint_${v}_linux_amd64.tar.gz` | `actionlint` |
| yq | binary | `https://github.com/mikefarah/yq/releases/download/v${v}/yq_linux_amd64` | `yq` |
| openspec | tar.gz | `https://github.com/Fission-AI/OpenSpec/releases/download/v${v}/openspec-linux-x64.tar.gz` | `openspec` |
| uv | tar.gz | `https://github.com/astral-sh/uv/releases/download/${v}/uv-x86_64-unknown-linux-gnu.tar.gz` | `uv-x86_64-unknown-linux-gnu/{uv,uvx}` |
| bats | git | `https://github.com/bats-core/bats-core.git`, tag `v${v}` | whole tree; `bin/bats` |

The supported kinds are `tar.gz`, `tar.xz`, `binary` and `git`. `--list` prints the
table's tool names, which `check-versions` uses.

For one run:

1. Resolve the platform (`uname -s`, and `uname -m` mapped as in D5), then take the
   install lock for the whole run: `mkdir -p "$OSS_PLATFORM_HOME"`, fd 8 on
   `$OSS_PLATFORM_HOME/.install.lock`, `flock -w 600 8`. Without `flock` it warns and
   continues.
2. For each tool, find the version (`<TOOL>_VERSION`, or the key named by
   `<TOOL>_VERSION_KEY`) and the pin: `<TOOL>_SHA256_LINUX_<ARCH>`, else
   `<TOOL>_SHA256_ANY`, else `<TOOL>_COMMIT`. If none exists, die with "missing
   <TOOL>_SHA256_LINUX_<ARCH> (or <TOOL>_SHA256_ANY) in versions.env".
3. The store directory is `$OSS_PLATFORM_HOME/tools/<tool>/<version>/`. If its `.pin`
   stamp equals the pin, the tool is up to date and nothing is downloaded.
4. Otherwise fetch into a fresh `mktemp -d "$OSS_PLATFORM_HOME/tmp/<tool>.XXXX"`:
   - downloads use `curl -fsSL --retry 3` and then `sha256sum -c`. On a mismatch, die
     with "checksum mismatch for <tool> <version>: expected <a>, got <b>";
   - git tools use `git -c advice.detachedHead=false clone --quiet --depth 1 --branch v${v}`.
     If `git rev-parse HEAD` differs from `<TOOL>_COMMIT`, die with "commit mismatch for
     <tool> <version>: expected <a>, got <b>". Otherwise remove `.git`.

   Either failure removes the temporary directory, so nothing lands in the store.
5. Unpack in the temporary directory, write the stamp, and `mv -T` the tree into the
   store directory. The rename is atomic on one filesystem, because the temporary
   directory is under `$OSS_PLATFORM_HOME/tmp`. Unlike a plain `mv`, it fails rather than
   nesting when the target already exists, and under the lock that means a broken
   earlier install, which the script names. Other versions are never deleted: another
   checkout may pin them. Removing `$OSS_PLATFORM_HOME/tools` is always safe, and the
   next install downloads again.
6. Link, always, including when the tool was up to date:
   `ln -sfn <store>/<member> "$ROOT/.tools/bin/<command>"`. The links belong to this
   checkout, and the justfile puts `.tools/bin` first on `PATH`.
7. With `--link-user-bin` (used by `setup-server`), also link the command into
   `~/.local/bin`, but only if nothing is there or the existing entry is a symlink into
   `$OSS_PLATFORM_HOME`. Otherwise keep the file and report `kept ~/.local/bin/<cmd>`.
8. When `GITHUB_PATH` is set, append `$ROOT/.tools/bin` to it, so the CI bootstrap step
   is a single command.
9. Print one line per tool (`<tool> <version> installed|up to date|kept`), unless
   `--quiet`.

`OSS_PLATFORM_VERSIONS_FILE` overrides the path of `versions.env`; only the tests use
it. The script needs only bash, curl, git, tar, xz, sha256sum and coreutils, so it runs
before just exists.

**Tool groups.** `TOOLS_CHECK` holds what `just check` and CI need; `just install-tools`
installs it wherever it runs, with links only in the checkout. `TOOLS_SERVER` holds what
server recipes need; `just setup-server` is a server recipe, so it runs on the server and
calls `install-tools.sh --link-user-bin server`, which puts the tools on the server's
interactive PATH (`~/.local/bin`) without overwriting anything the owner installed. A
later change may add another group (for example workstation-only tools) only with a
recipe that installs it. CI gets its tools only through `just install-tools`, never
through setup actions.

**Difference from the original brief.** The repository's brief has `just install-tools` put
the server tools into `~/.local/bin`. Here `just setup-server` does that on the server, through a
store plus links, and `just install-tools` installs only the check tools. The split keeps
`install-tools` safe on the workstation, whose `~/.local/bin` holds the owner's own
builds, and makes the server step explicit and delegated. ADR 003 records it.

**`scripts/setup-server.sh`** installs `TOOLS_SERVER` with `--link-user-bin`, then prints
the host identity (host name, OS, kernel, architecture, CPUs, memory, free disk in the
home directory) and the tool table. It checks no prerequisites: `verify-host` from
`add-platform-foundation` owns docker, cgroup and BTF checks. It exits non-zero only if
the installation fails.

### D7. Python tools for the checks

`tools/pyproject.toml`:

```toml
[project]
name = "oss-platform-tools"
version = "0"
description = "Python tools that the repository's checks run; not shipped."
requires-python = ">=3.12"
dependencies = ["yamllint==1.38.0", "check-jsonschema==0.40.0"]

[tool.uv]
package = false
```

`tools/uv.lock` is created with the pinned uv (`uv lock --project tools`) and records
every distribution's hash. `just install-tools` runs
`uv sync --project tools --locked`, which fails if the lock is stale. The checks call
`tools/.venv/bin/yamllint` and `tools/.venv/bin/check-jsonschema` directly. uv uses the
machine's Python 3.12 or later.

**Alternative.** `pip install --require-hashes` against a hand-kept requirements file
works, but uv is pinned anyway (the `osp` CLI will need it) and Dependabot's `uv`
ecosystem keeps the lock current.

**Licence (deviation, found by the first Security run).** yamllint is
`GPL-3.0-or-later`, which the shared workflow's default grant policy denies. It runs only
as a separate process in `just check-lint` and is never linked into or shipped with
anything this repository distributes, so it is accepted by name in
`.github/licences-policy.yaml` (D18) rather than replaced.

### D8. CI workflows

`.github/workflows/ci.yml`:

```yaml
name: "CI"

on:
  pull_request:
  push:
    branches: [main]

permissions: {}

env:
  OSS_PLATFORM_SERVER: local # server recipes run on the runner; CI never opens ssh

concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

jobs:

  check:
    name: "Check"
    runs-on: ubuntu-26.04
    timeout-minutes: 15
    permissions:
      contents: read # read the repository; nothing else
    defaults:
      run:
        shell: bash
    steps:
      - name: Checkout ${{ github.ref }}
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - name: Install just from versions.env
        run: scripts/install-tools.sh just
      - name: Install the pinned tools
        run: just install-tools
      - name: Run every offline check
        run: just check

  result:
    name: "Result"
    needs: [check]
    if: ${{ always() }}
    runs-on: ubuntu-26.04
    timeout-minutes: 5
    permissions: {} # reads only the needs context
    steps:
      - name: Require every job to succeed
        env:
          RESULTS: ${{ join(needs.*.result, ' ') }}
        run: |
          for r in $RESULTS; do
            [[ "$r" == success ]] || { echo "::error::a CI job finished as '$r'"; exit 1; }
          done
```

`Result` is a required check, so later changes can add parallel jobs (each added to
`needs`) without touching the ruleset. The two exceptions to "CI calls only recipes" are
the `Install just from versions.env` step (just cannot install itself) and the gate's
inline shell.

`.github/actionlint.yaml`:

```yaml
# Runner labels this repository allows. check-workflows accepts only these labels.
# actionlint 1.7.12 also needs the list, because it predates the GitHub-hosted
# ubuntu-26.04 label and would otherwise report it as unknown.
self-hosted-runner:
  labels:
    - ubuntu-26.04
```

Moving runners means editing this list and the workflows together. The file stays when
actionlint learns the label, because it is also the allowlist.

`.github/workflows/draft-release.yml`:

- Triggers on `push` to `main`, with `permissions: {}` and
  `env: {OSS_PLATFORM_SERVER: local}` at the top and concurrency group `draft-release`
  (`cancel-in-progress: false`).
- One job, "Draft release", on `ubuntu-26.04` with `timeout-minutes: 10` and
  `contents: write`, commented "replace the draft release".
- Steps: checkout with `fetch-depth: 0` and `persist-credentials: false`, then
  `scripts/install-tools.sh just`, then `just draft-release` with
  `GH_TOKEN: ${{ github.token }}`.

`.github/workflows/security.yml` is described in D18.

`scripts/check-workflows.sh [dir]` uses yq to enforce the conventions:

- top-level `permissions: {}`;
- every job-level permission entry carries a line comment saying why (`{}` needs none);
- a job with `runs-on` (a runner job) sets `timeout-minutes`, and its `runs-on` is a
  single label listed in `.github/actionlint.yaml`, so `-latest` labels and unlisted
  images fail;
- a job with `uses:` (a reusable-workflow caller) has no `runs-on` or `timeout-minutes`
  (actionlint rejects them), pins `owner/repo/path@<40 hex>` with a `# v…` comment, and
  sets `permissions:` explicitly;
- every step `uses:` is local (`./…`) or `owner/repo[/path]@<40 hex>` followed by a
  `# v…` comment;
- `persist-credentials: false` on every `actions/checkout` step.

actionlint covers syntax, expressions and the embedded shell (it runs the pinned
ShellCheck it finds on `PATH`) and reads `.github/actionlint.yaml` by itself.

### D9. The checks

`scripts/check-lint.sh [step…]` runs every step through `report.sh`'s `check`, so each
prints `PASS <step>` or `FAIL <step>: <reason>`, then the summary from `report_exit`, and
exits 1 if any step failed. Named steps run only those, which the tests and quick local
runs use; a step's name is its row below in kebab case (`justfile-format`,
`justfile-conventions`, `script-tests`). Files come from
`git ls-files --cached --others --exclude-standard`, so ignored and vendored paths are
never linted.

| Step | Command | Scope |
| --- | --- | --- |
| shellcheck | `shellcheck --severity=style --external-sources`; for `*.bats` also `--exclude=SC2016,SC2030,SC2031` (each `@test` is a subshell, and tests write literal shell into fakes) | `*.sh`, `*.bash`, `*.bats`, `versions.env` |
| yamllint | `tools/.venv/bin/yamllint --strict -c .yamllint.yaml` | `*.yml`, `*.yaml` |
| actionlint | `actionlint` | `.github/workflows/` (config `.github/actionlint.yaml`) |
| workflows | `scripts/check-workflows.sh` | `.github/workflows/` (D8) |
| dependabot | `tools/.venv/bin/check-jsonschema --builtin-schema vendor.dependabot`, then one `uv` entry per tracked `uv.lock` directory | `.github/dependabot.yml` |
| versions | `scripts/check-versions.sh` | `versions.env` (below) |
| justfile format | `just --fmt --check --justfile <file>` per file | `justfile`, `*.just` |
| justfile conventions | `scripts/check-justfile.sh` | every recipe in the dump, and `mod` lines (D2) |
| json | `jq empty` | `*.json` |
| gitignore | reject lines starting with `!` | every `.gitignore` |
| script tests | each `scripts/<path>.sh` has `tests/<path>.bats`, or is named on a `# covers: scripts/<path>.sh` line of a tracked `*.bats` | `scripts/**/*.sh` |
| docs | `scripts/check-docs.sh` | Markdown (below) |
| openspec | `openspec validate --all --strict --no-interactive` | `openspec/` |

`.yamllint.yaml` extends `default` and changes four rules:

- `document-start: disable`;
- `truthy: {allowed-values: ["true", "false"], check-keys: false}`, because of the
  workflows' `on:` key;
- `line-length: {max: 140, allow-non-breakable-inline-mappings: true}`;
- `comments: {min-spaces-from-content: 1}`.

`scripts/check-versions.sh [file]` enforces the format in D5:

- every line is blank, a comment, or `^[A-Z][A-Z0-9_]*=`;
- no key appears twice (the message names the key and both line numbers);
- `*_SHA256_*` values are 64 lower-case hex digits, `*_COMMIT` values 40;
- a `*_VERSION_KEY` names a key that exists;
- every tool in a `TOOLS_*` group has `_VERSION` or `_VERSION_KEY` (not both), has
  `_SHA256_LINUX_AMD64`, `_SHA256_ANY` or `_COMMIT` (the message names the expected key),
  and appears in `scripts/install-tools.sh --list`.

`scripts/check-docs.sh [root]` checks:

- Every relative link in tracked Markdown outside `openspec/` resolves to a file
  (anchors are stripped; `http(s):` and `mailto:` links are skipped).
- Every `just <recipe>` inside code spans or fenced blocks in `README.md`, `AGENTS.md`
  and `docs/*.md` (not `docs/adr/`, which is historical) names a recipe listed by
  `just --summary`.
- Every `docs/adr/NNN-*.md` other than `000` is linked from `docs/adr/README.md` and has
  a `| Status |` header row with one of Proposed, Accepted, Superseded or Deprecated.
- `CLAUDE.md` is exactly `@AGENTS.md` and a newline, and `AGENTS.md` has the headings
  `## Where the truth lives` and `## Binding rules`.
- In the README's `## Roadmap` table, a row whose first cell is a change id in
  backticks reads Done exactly when `openspec/changes/archive/*-<id>` exists, and
  Planned otherwise.
- In `docs/capstone.md`, IDs in the first column are unique, and each entry of the
  "Delivered by" column is a change with a folder under `openspec/changes/` or its
  archive, or an `owner/repo` reference to another repository (not checked locally).

`just check-tests` runs `bats --recursive tests`, so later changes' `tests/<capability>/`
folders run without a recipe edit. Fixture files never end in `.bats`. The tests use
fakes, not mocks. `tests/helpers.bash`, loaded by every test:

- puts `$BATS_TEST_TMPDIR/bin` first on `PATH` and provides `fake <cmd>`, which installs
  there, for one test, a small fake `ssh`, `rsync`, `curl`, `git`, `hostname`, `uname`,
  `gh` or `drawio` that appends its argv to `$BATS_TEST_TMPDIR/calls.log` and behaves as
  `FAKE_*` variables say (tests that need the real command, such as the rsync tests,
  simply do not fake it);
- sets `HOME=$BATS_TEST_TMPDIR/home`, `XDG_CONFIG_HOME=$HOME/.config`,
  `XDG_RUNTIME_DIR=$BATS_TEST_TMPDIR/run`, `OSS_PLATFORM_HOME=$BATS_TEST_TMPDIR/store` and
  `OSS_PLATFORM_SERVER=u-server`, and unsets `CI`, `GITHUB_ACTIONS`, `GITHUB_PATH`,
  `GH_TOKEN`, `OSS_PLATFORM_ON_SERVER`, `OSS_PLATFORM_LOCKED` and
  `OSS_PLATFORM_VERSIONS_FILE`, so a contributor's own settings never leak into a test;
- isolates git, so fixture repositories behave the same on the workstation (which signs
  commits) and on a runner (which has no identity): `GIT_CONFIG_GLOBAL=/dev/null`,
  `GIT_CONFIG_NOSYSTEM=1`, and `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`,
  `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` set to a test identity. Fixture tags are
  lightweight.

| Test file | Proves |
| --- | --- |
| `lib/common.bats` | `load_versions` dies naming a missing key; `die` status; `require_cmd` |
| `lib/report.bats` | PASS/WARN/FAIL lines, summary, non-zero only on FAIL |
| `lib/delegate.bats` | `run_here` rules (and that `CI=true` changes nothing); host part stripping; `sync_rsync_args` contents |
| `install-tools.bats` | checksum match installs and links; mismatch leaves nothing; git commit mismatch leaves nothing; second run downloads nothing and re-creates a removed link; unsupported machine type names the key; `--link-user-bin` keeps a foreign file; `GITHUB_PATH` gets `.tools/bin`; two installs in parallel leave exactly one complete store directory |
| `on-server.bats` | the three run-here rules; implementation lookup (top level, capability folder, ambiguous, missing, `--run`); delegated ssh argv (`-o BatchMode=yes`, host, a `bash -c` prefix, `cd`, marker, `just <recipe>` with `'a b'` and `=x`), the remote string also run through `zsh -c` when zsh is installed; no workstation values; exit status 3; unreachable host message; busy server exits 75; a nested call with `OSS_PLATFORM_LOCKED=1` does not wait |
| `sync-server.bats` | real local rsync with `sync_rsync_args`: `.env`, `.tools/` and `.claude/worktrees/` not copied; a file ignored only by a fake global excludes file (`XDG_CONFIG_HOME`) or `info/exclude` not copied; `!` lines in those files dropped with a warning; deleted file removed; remote `tools/.venv/` kept on the first sync |
| `setup-server.bats` | installs `TOOLS_SERVER` with `--link-user-bin`; prints host and tool table; no docker call |
| `check-lint.bats` | all steps run after a failure; PASS/FAIL lines and summary; step selection; script without a test; uv project without a Dependabot entry |
| `check-versions.bats` | duplicate key; malformed checksum and commit; missing checksum names the key; `_VERSION_KEY` alias; tool missing from the installer table |
| `check-justfile.bats` | fixtures: bad name; no description; no group; server recipe without an implementation; ambiguous implementation; `lint` in an imported file; `mod` line; recipe with groups `delivery` and `server` held to the server shape; `verify` accepted |
| `check-workflows.bats` | fixtures: tag-pinned action; runner job without timeout; label not in `actionlint.yaml` (`ubuntu-24.04`, `ubuntu-latest`); no top-level `permissions: {}`; permission without comment; checkout persisting credentials; reusable caller with SHA, comment and permissions passes; caller with a tag ref or without permissions fails |
| `check-docs.bats` | broken link; unknown recipe; ADR missing from the index; bad status; `CLAUDE.md` content; missing `AGENTS.md` heading; roadmap row out of step with the archive; duplicate capstone ID; unknown delivering change; `owner/repo` accepted |
| `next-version.bats` | the cases in D13 against a temporary git repository |
| `draft-release.bats` | old drafts deleted before one draft is created with `--draft --generate-notes --target <sha>` |
| `publish-release.bats` | refuses unless exactly one draft exists; publishes with `--draft=false --latest` |
| `apply-rulesets.bats` | create when a name is missing, update by id when it exists; unmanaged ruleset untouched; file without the prefix rejected |
| `diff-rulesets.bats` | equal content exits 0; missing `required_signatures` prints `file=… github=…` and exits 1; missing managed ruleset exits 1; a `bypass` rule suite prints actor, time and commit and exits 1 |
| `apply-repo-settings.bats` | the calls in D11 order, including `PUT …/immutable-releases` |
| `merge-pr.bats` | refuses on a failed, missing or pending required check, on any other failed check run, on a draft or closed pull request, without calling `gh pr merge`; behind branch updates and exits 75; all green runs `gh pr merge <n> --squash --auto --match-head-commit <sha>` |
| `export-diagrams.bats` | page names read from the file map to 1-based indexes and slugs; missing drawio message; no display and no `xvfb-run` message |
| `justfile.bats` | `just --evaluate PATH` starts with `<checkout>/.tools/bin`; `just` lists the groups |
| `rulesets.bats` | jq assertions on `.github/rulesets/*.json` and `.github/repository.json` (D10, D11) |
| `repository-files.bats` | PR template headings and checklist; release categories order; `.project-version` is an integer |

### D10. Rulesets as code

`.github/rulesets/main.json` holds the REST payload as it is:

```json
{
  "name": "Managed: main",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "bypass_actors": [
    { "actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request" }
  ],
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    { "type": "required_linear_history" },
    { "type": "required_signatures" },
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 0,
        "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": true,
        "allowed_merge_methods": ["squash"] } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": true,
        "do_not_enforce_on_create": false,
        "required_status_checks": [
          { "context": "Result", "integration_id": 15368 },
          { "context": "Security / Result", "integration_id": 15368 } ] } }
  ]
}
```

`.github/rulesets/release-tags.json` is named "Managed: release tags":

- `target: tag`, matching `refs/tags/v*`;
- rules `deletion`, `non_fast_forward` and `update`;
- bypass for `RepositoryRole` 5 with `bypass_mode: always`, so the owner can repair a
  tag that is not yet a published release.

Creating tags is not restricted, so publishing a release still works. Published releases
are protected beyond this ruleset by GitHub's immutable releases (D11), which apply to
the admin too.

Choices, and the alternatives that lost:

- **0 approvals.** There is a single maintainer. Requiring one approval would block every
  pull request or force a bypass on each one.
- **Bypass mode.** Repository role 5 is admin. With `pull_request` mode the admin can
  merge a pull request past a failing rule in an emergency, but cannot push straight to
  `main`. `always` would allow direct pushes. Because automation uses the owner's token,
  the bypass is also a risk, and D12 closes it as far as files can: merges go through
  `just merge-pr`, and `diff-rulesets` reports any bypass.
- **`strict_required_status_checks_policy: true`.** A pull request must be tested against
  the current `main`. That costs a branch update when pull requests queue, but keeps
  `main` green.
- **No merge queue.** Merge queues are not available on user-owned repositories.
- **`integration_id` 15368** is the GitHub Actions app, so a commit status from another
  source cannot satisfy `Result` or `Security / Result`.

`scripts/apply-rulesets.sh` works as follows:

1. The repository is `OSS_PLATFORM_REPO`, or else
   `gh repo view --json nameWithOwner -q .nameWithOwner`.
2. List the rulesets with `gh api --paginate "repos/$repo/rulesets?includes_parents=false"`.
3. For each file, require the `Managed: ` prefix, then `PUT repos/$repo/rulesets/<id>`
   when a ruleset of that name exists, or `POST repos/$repo/rulesets` when it does not.
   Print `created` or `updated` per name.
4. Never delete. A managed ruleset with no file produces a warning.

`scripts/diff-rulesets.sh` does two things and exits 1 if either finds anything:

- **Drift.** It fetches each managed ruleset by id and compares `name`, `target`,
  `enforcement`, `conditions` and `bypass_actors` (sorted by `actor_id`), and each rule by
  `type`, but only the parameter keys the file sets. That way, defaults GitHub adds later
  do not show up as drift. It prints `<ruleset>: <path>: file=<x> github=<y>`, and reports
  rules on GitHub that are missing from the file and managed rulesets that are missing on
  GitHub.
- **Bypasses.** It lists
  `GET repos/$repo/rulesets/rule-suites?ref=refs/heads/main&rule_suite_result=bypass&time_period=week`
  and prints `bypass: <actor_name> <pushed_at> <after_sha>` for each. An intentional
  emergency bypass therefore stays visible for a week and must be explained in the pull
  request that caused it.

Both scripts use whatever login `gh` has; the owner runs them with
`GH_TOKEN="$(gh auth token -u u-ways)"`.

### D11. Repository settings as code

`.github/repository.json`:

```json
{
  "repository": {
    "description": "An open-source internal developer platform on OpenChoreo: golden paths, guardrails, progressive delivery and observability on one k3d cluster.",
    "has_issues": true, "has_projects": false, "has_wiki": false, "has_discussions": false,
    "allow_squash_merge": true, "allow_merge_commit": false, "allow_rebase_merge": false,
    "allow_auto_merge": true, "allow_update_branch": true, "delete_branch_on_merge": true,
    "squash_merge_commit_title": "PR_TITLE", "squash_merge_commit_message": "PR_BODY",
    "security_and_analysis": {
      "secret_scanning": { "status": "enabled" },
      "secret_scanning_push_protection": { "status": "enabled" }
    }
  },
  "topics": ["internal-developer-platform", "platform-engineering", "openchoreo", "kubernetes",
             "k3d", "gatekeeper", "falco", "argo-rollouts", "openspec", "just"],
  "labels": [{ "name": "dependencies", "color": "0366d6", "description": "Dependency updates (release notes group them)" }],
  "vulnerability_alerts": true,
  "automated_security_fixes": true,
  "immutable_releases": true,
  "actions_workflow_permissions": { "default_workflow_permissions": "read", "can_approve_pull_request_reviews": false }
}
```

`scripts/apply-repo-settings.sh` applies the settings in dependency order:

1. `PUT repos/$repo/vulnerability-alerts`
2. `PUT repos/$repo/automated-security-fixes`
3. `PATCH repos/$repo` with `.repository`
4. `PUT repos/$repo/topics` with `{names: .topics}`
5. each label in `.labels`: `PATCH repos/$repo/labels/<name>` when it exists, else
   `POST repos/$repo/labels`. The repository had no `dependencies` label (checked on
   2026-12-01), and Dependabot ignores a configured label that does not exist, so without
   it the release notes' "Dependency updates" category would stay empty.
6. `PUT repos/$repo/actions/permissions/workflow`
7. `PUT repos/$repo/immutable-releases` ("Enable immutable releases" in the REST
   reference), then `GET` the same path and require `enabled: true`.

A setting that the file sets to `false` (`vulnerability_alerts`, `automated_security_fixes`,
`immutable_releases`) is switched off with `DELETE` on the same path.

Every call is idempotent. A squash commit message taken from the pull request body keeps
the What/Why/How/Test text in the history of `main`. Immutable releases lock a published
release's tag and assets for everyone, the admin included; drafts stay editable, so the
draft-then-publish flow in D13 is unaffected. If the `PUT` is refused, the fallback is the
owner switching on immutable releases in the repository's settings, and the `GET` check
still proves it.

### D12. Merging

`scripts/merge-pr.sh <number>`:

1. The repository is resolved as in D10.
2. `gh pr view <n> --json state,isDraft,headRefOid,mergeStateStatus,baseRefName`. Refuse
   unless the pull request is open and not a draft.
3. Read the required checks from GitHub, not from the checkout:
   `gh api repos/$repo/rules/branches/<base>` (`main` for every pull request here), taking
   the contexts and integration ids of the `required_status_checks` rule. Refuse when the
   base branch has none, because then nothing would hold the merge back (the rulesets
   are not applied yet).
4. For the head commit, list the check runs (`gh api --paginate
   "repos/$repo/commits/<sha>/check-runs?filter=latest"`). Refuse, naming the check and the
   commit, unless every required context has a completed run from its integration with
   conclusion `success`. Also refuse if any other completed run concluded `failure`,
   `timed_out`, `cancelled` or `action_required`. Refusing makes no merge request.
5. If `mergeStateStatus` is `BEHIND`, run `gh pr update-branch <n>` and exit 75 with
   "branch updated; re-run once the checks pass", because the strict policy requires
   checks on the updated head.
6. Otherwise run `gh pr merge <n> --squash --auto --match-head-commit <sha>`. gh merges
   at once when GitHub reports the pull request as mergeable and otherwise enables
   auto-merge, which GitHub only completes when the rules pass. Both paths are bound to
   the head commit the checks were read on.

`AGENTS.md` allows merges only through this recipe. It forbids `gh pr merge` used
directly, `--admin`, and raw merge calls (`PUT repos/…/pulls/<n>/merge`, GraphQL
`mergePullRequest`). Those raw calls are the gap the recipe cannot close by itself: for
the owner's token GitHub may honour the bypass on the synchronous merge endpoint. The
rule-suite listing in `diff-rulesets` makes any such merge visible.

**Alternatives.** Removing the bypass actor would close the gap fully, but the maintainer
keeps an owner bypass for emergencies. `gh pr merge --auto` without the recipe's own check
would merge at once whenever GitHub reports the pull request as mergeable, and we could
not confirm from official documentation how that state is computed for a bypass-capable
token, so the recipe checks first.

### D13. Releases and versioning

- **`.project-version`** holds the major version as an integer, starting at `0`. Major
  0 means "under construction". Moving to `1` is a release decision recorded in an ADR
  when it is taken; this change does not schedule it.
- **`scripts/next-version.sh`** reads `.project-version` at the git top level, collects
  `git tag -l "v<major>.*"` filtered to `^v<major>\.[0-9]+\.[0-9]+$`, and sorts with
  `sort -V`. With no tag it prints `v0.1.0` (major 0) or `v<major>.0.0`; otherwise it
  increases the minor by one and resets the patch. It dies if any tag has a higher major
  than `.project-version`. Each merged OpenSpec change is a feature, hence minor bumps.
  For a patch release, edit the draft's tag before publishing; `docs/RELEASING.md` says
  how.
- **`scripts/draft-release.sh`** deletes every existing draft
  (`gh release list --json tagName,isDraft`, then `gh release delete <tag> --yes`) and
  creates one:
  `gh release create "$next" --draft --title "$next" --target "${GITHUB_SHA:-$(git rev-parse HEAD)}" --generate-notes`.
- **`scripts/publish-release.sh`** requires exactly one draft and runs
  `gh release edit "$tag" --draft=false --latest`. GitHub then creates the tag on the
  draft's target commit, and immutable releases lock it.
- **`.github/release.yml`** has two categories, the specific one first: "⬆️ Dependency
  updates" (label `dependencies`) and "🔧 Changes" (`*`). There is no CHANGELOG file;
  the release notes are the changelog.

### D14. Contribution files

- **`.github/PULL_REQUEST_TEMPLATE.md`**: the headings `### What 💡`, `### Why 🤔`,
  `### How 📖` and `### Test 🧪`, each followed by an HTML comment prompt. The prompts
  are: the net effect in one or two sentences; the problem and the OpenSpec change it
  implements; the approach and anything a reviewer should look at (lasting reasoning
  belongs in an ADR or `design.md`); the exact commands run and the result that matters.
  Then `### Checklist` with three items:
  - `just check` passes locally.
  - Tests prove the change, or it needs none.
  - The OpenSpec change is updated; no secrets, private references or tool attribution.
- **`.github/dependabot.yml`**: `version: 2` with two entries.
  - `github-actions` at `/`: weekly on Monday, all actions grouped into one pull request
    (`groups.github-actions.patterns: ["*"]`), `commit-message: {prefix: "ci", include: "scope"}`,
    labels `[dependencies]`, `cooldown: {default-days: 7}`.
  - `uv` at `/tools`: weekly, `commit-message: {prefix: "build", include: "scope"}`,
    labels `[dependencies]`, same cooldown.
  - Each later uv project adds its own `uv` entry; `check-lint` enforces it.
  - With a weekly schedule and a 7-day cooldown, an update arrives about 7 to 14 days
    after its release.
  - `versions.env` has no Dependabot ecosystem. Its bumps are manual (D5).
- **`AGENTS.md`**. The opening line says this file holds rules only, and that current
  state is linked rather than copied. Then three sections:
  - **`## Where the truth lives`:**
    - behaviour: `openspec/specs/`, with changes in flight in `openspec/changes/`;
    - decisions: `docs/adr/README.md`; ADRs win over other documents;
    - the big picture: `docs/masterplan.drawio`;
    - commands: the `justfile` and `just/*.just` (`just` lists them);
    - versions: `versions.env`;
    - capstone coverage: `docs/capstone.md`;
    - GitHub settings: `.github/rulesets/` and `.github/repository.json`.
  - **`## Binding rules`**, each a bold lead-in and one or two sentences:
    - just is the only command surface. CI, docs and checks call recipes. A repeatable
      operation becomes a recipe, its logic goes in `scripts/` with a bats test, and
      hand-run authoring tools (git, gh, openspec, draw.io) are fine.
    - Server recipes run on the server through delegation. Never copy credentials or
      `.env` to the server, and change the cluster only through recipes (read-only
      inspection is fine).
    - Specs first: an OpenSpec change validated with `--strict`, implemented task by
      task, and archived in the implementing pull request.
    - Every task ends with `just check` green.
    - Every pin lives in `versions.env`, apart from the exceptions it names. No `latest`
      and no floating tags.
    - Secrets are generated per cluster into Kubernetes Secrets, never committed, never
      printed in logs, and no default passwords are left in place.
    - Conventional Commits (`type(scope): summary`, lower-case, present tense; types
      feat, fix, docs, refactor, test, build, ci, chore; `!` for breaking) and signed
      commits. Branches are named `<type>/<short-kebab-summary>` with one of those types.
      Pull requests use the template.
    - Merge only with `just merge-pr <number>`. Never use `gh pr merge` directly,
      `--admin`, or the REST or GraphQL merge calls, and never bypass a ruleset.
    - Independence: this is personal open-source work. Never name or hint at an employer
      or client, and never copy from private repositories, internal tools, tickets or
      URLs; express conventions as this project's own.
    - Open source only: depend only on open-source tools and on services that are free
      for public repositories.
    - No tool attribution: no AI or assistant co-author trailers, no "generated with"
      lines, no assistant names as authors in commits, pull requests, code or docs.
    - Writing: British English, plain direct prose, sentence-case headings, emoji only
      in the pull request template and the release-note categories.
  - **`## Finding your way`:** layout conventions rather than a file list, namely
    `just/<capability>.just`, `scripts/<capability>/<recipe>.sh` ↔
    `tests/<capability>/<recipe>.bats`, groups ↔ where recipes run, `scripts/lib/` for
    shared helpers, and `tools/` for check tooling.
- **`CLAUDE.md`**: exactly `@AGENTS.md` and a newline.

### D15. README

1. `# oss-platform` and the CI badge.
2. A pitch paragraph: an open-source internal developer platform for one server, built
   on OpenChoreo. A developer creates a service from a template with one command, and
   the platform takes it from pull request to a canary release in production, with
   policy guardrails, runtime security and observability on the way. It is built in
   public, one OpenSpec change at a time, and doubles as a platform-engineering capstone
   (link to `docs/capstone.md`).
3. The image `docs/masterplan-1-golden-path.png`, then links to the two other pages and
   the source `docs/masterplan.drawio`, with "To change the diagram, edit the `.drawio`
   file in draw.io and run `just export-diagrams`."
4. `## Quick start`. Requirements: a Linux x86-64 server with Docker, and a workstation
   with just ≥ 1.53, ssh, rsync and git. They can be the same machine. A fenced block
   with inline comments: `just`, `just install-tools`, `just check`, `just setup-server`.
   Then one paragraph on the workstation and server split (`.env.example`,
   `OSS_PLATFORM_SERVER`, `local`).
5. `## Layout`: the D1 tree trimmed to one line per entry, plus `just/` as "capability
   recipes (added by later changes)".
6. `## Roadmap`: a table of the ten changes in order (Change | Delivers | Status). A row
   reads Done when its change folder is in `openspec/changes/archive/`, otherwise
   Planned; `check-docs` enforces this, so the archiving pull request flips the row.
7. `## Contributing`: `AGENTS.md`, `docs/RELEASING.md`, `docs/adr/README.md`.
8. `## Licence`: MIT, `LICENSE`.

### D16. ADRs and the capstone coverage document

- **`docs/adr/README.md`** covers four things:
  - Purpose.
  - Writing rules: one decision per ADR, readable on its own, every claim linked to a
    public source, about 100 lines or fewer, true when written (facts dated), British
    English, sentence-case headings, and no mention of the tools used to write it. An
    accepted ADR is never rewritten; a new one supersedes it.
  - Statuses: Proposed, Accepted, Superseded, Deprecated.
  - An index `| ADR | Decision | Status |`, which is the only place where supersession
    is recorded.
- **`000-template.md`**: `# ADR NNN: <the decision, as an imperative>`, the header table
  `| Status | Date | Owner | Deciders | Ticket |`, then `## Problem statement`,
  `## Decision`, `## Reasons for <the decision>` (a short paragraph plus
  `| Alternative | Reason not chosen |`), `## Consequences` (**Positive:**, **Negative:**
  and **Neutral:** bullets), `## Work needed` (optional) and `## Related documents`.
  Owner and Deciders: `u-ways`. Status Accepted, dated the day the implementing pull
  request is merged.
- **001, "Build the IDP on OpenChoreo"** (`001-build-the-idp-on-openchoreo.md`).
  - Problem: the course's reference stack is hand-built (kind, Keycloak, a bespoke Teams
    API, operator and UI) and its repository has no licence, so it can be neither reused
    nor maintained in public.
  - Decision: OpenChoreo v1.3.x (v1.3.3 on 29 Oct 2026) on k3d with ThunderID.
  - Evidence:
    - Apache-2.0 and CNCF Sandbox: https://github.com/openchoreo/openchoreo and
      https://www.cncf.io/projects/openchoreo/
    - control, data, CI and observability planes plus a Backstage-based portal: the
      README at `v1.3.3`;
    - a k3d single-cluster install with Thunder values:
      `https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d/single-cluster`;
    - ComponentTypes render arbitrary CEL-templated resources (the `service` sample
      renders HTTPRoute and ExternalSecret):
      `.../blob/v1.3.3/samples/getting-started/component-types/service.yaml`.
  - Alternatives:
    - the bespoke kind + Keycloak stack from the course: unlicensed code to rewrite,
      with every portal, auth and reconciliation piece ours to maintain;
    - a Backstage-only portal on plain Kubernetes: a catalogue and templates, but no
      environments, promotion or runtime abstractions, so the control plane would still
      be bespoke.
  - Consequences, including the capstone fit:
    - `workloadType` is limited to `deployment|statefulset|cronjob|job|proxy`, and the
      primary resource's id must match it
      (`.../blob/v1.3.3/api/v1alpha1/componenttype_types.go#L57-L65`). So production
      either renders an Argo Rollout from a custom ClusterComponentType (to be proven by
      a spike in `add-progressive-delivery`), or renders a Deployment scaled to 0 plus a
      Rollout with `workloadRef` (the fallback).
    - Gatekeeper must be scoped so that OpenChoreo's own components pass.
    - The footprint is larger.
    - The API is still `v1alpha1`.
- **002, "Adopt spec-driven development with OpenSpec"**
  (`002-adopt-spec-driven-development-with-openspec.md`).
  - Problem: ten changes built largely by automation need a reviewable contract before
    the code.
  - Decision: OpenSpec 2.x, with changes as proposal, delta specs, design and tasks;
    `--strict` validation in CI; archive in the implementing pull request.
  - Evidence: MIT licence and release binaries with checksums,
    https://github.com/Fission-AI/OpenSpec/releases/tag/v2.2.0.
  - Alternatives:
    - ADRs and issues only: no testable requirements and no living spec;
    - GitHub Spec Kit (MIT): heavier per-feature scaffolding that is tied to agent
      prompts, and no delta-and-archive model for living specs;
    - free-form design docs: nothing to validate in CI.
- **003, "Use just as the only command surface"**
  (`003-use-just-as-the-only-command-surface.md`).
  - Decision: one justfile, with capability files imported into it, on the workstation,
    the server and CI; `[verb]-[noun]` names; groups by where a recipe runs; server
    recipes delegated by rsync and ssh (D3, D4); check tools installed by
    `just install-tools`, server tools by `just setup-server` (D6).
  - Evidence: the just manual at 1.59.0 for `recipe_name()`, groups, `import` and
    positional arguments; just is licensed CC0-1.0.
  - Alternatives:
    - GNU Make: tab-sensitive, `.PHONY` boilerplate, awkward argument passing, no
      built-in listing;
    - Task (MIT): YAML recipes, harder to read for shell-heavy work;
    - bare scripts: no discoverable list and nothing to enforce names.
- **`docs/capstone.md`** is the capstone coverage document. This change seeds it, and
  `add-capstone-demo` extends it in place (adding proof and its own sections) rather than
  replacing it. A short intro, then `| ID | Capstone item | Source | Delivered by | Proof |`.
  IDs are stable and never reused. Proof reads "added by the delivering change". There is
  no status column, because status would copy state that the archive already records.

  | ID | Capstone item (our words) | Source | Delivered by |
  | --- | --- | --- | --- |
  | AREA-1 | Cluster up with every platform pod healthy, Grafana reachable | M7 area: foundation | `add-platform-foundation`, `add-observability` |
  | AREA-2 | Gatekeeper blocks a non-compliant workload; Falco watches at runtime | M7 area: security | `add-policy-guardrails`, `add-runtime-security` |
  | AREA-3 | Platform API answers; at least three teams, each with its namespaces | M7 area: platform services | `add-openchoreo-core`, `add-team-tenancy` |
  | AREA-4 | A team's namespace appears within 30 s of creating the team and goes when the team is deleted | M7 area: automation | `add-team-tenancy` |
  | AREA-5 | CLI and portal both work; a team is created end to end through the UI | M7 area: user interfaces | `add-osp-cli`, `add-team-tenancy` |
  | AREA-6 | Portal → API → controllers → Kubernetes connected, with one state shown alike in every interface | M7 area: integration | `add-capstone-demo` |
  | M8-1 | Argo Rollouts installed with its CRDs | M8 checklist | `add-progressive-delivery` |
  | M8-2 | API image built, tagged in two versions and pushed to a registry | M8 checklist | `add-capstone-demo`, `u-ways/fastapi-app-template` |
  | M8-3 | Policy denies a plain Deployment in production | M8 checklist | `add-policy-guardrails` |
  | M8-4 | Policy denies a Rollout without a strategy | M8 checklist | `add-policy-guardrails` |
  | M8-5 | Policy allows a Deployment scaled to 0 behind a Rollout `workloadRef`, and leaves other namespaces alone | M8 checklist | `add-policy-guardrails` |
  | M8-6 | The API's Rollout is Healthy in production | M8 checklist | `add-progressive-delivery` |
  | M8-7 | Canary pauses at 25 %, promote completes it, abort returns to stable | M8 checklist | `add-progressive-delivery` |
  | M8-8 | Rollouts dashboard lists the Rollout as Healthy | M8 checklist | `add-progressive-delivery` |
  | M8-9 | Grafana shows the production pods and `rollout_info` | M8 checklist | `add-observability` |
  | GRD-1 | Images with critical CVEs denied | M2 guardrail | `add-policy-guardrails` |
  | GRD-2 | Missing `commit-sha` or coverage below the bar denied | M2 guardrail | `add-policy-guardrails` |
  | GRD-3 | Containers running as root denied at admission | M3 guardrail | `add-policy-guardrails` |
  | GRD-4 | Falco alerts on a runtime violation | M3 guardrail | `add-runtime-security` |
  | GAP-1 | CVE and coverage policies also cover `argoproj.io/Rollout` | Beyond the course | `add-policy-guardrails` |
  | GAP-2 | A failing canary rolls back on its own (AnalysisTemplate) | Beyond the course | `add-progressive-delivery` |
  | GAP-3 | Services validate JWTs | Beyond the course | `u-ways/fastapi-app-template` |
  | GAP-4 | Team reconciliation is level-triggered | Beyond the course | `add-team-tenancy` |
  | GAP-5 | The platform's own components pass its guardrails | Beyond the course | `add-policy-guardrails` |
  | RUB-T1 | Components running (15 points) | Rubric: technical | `add-capstone-demo` |
  | RUB-T2 | Security policies (10) | Rubric: technical | `add-policy-guardrails` |
  | RUB-T3 | API and CLI (10) | Rubric: technical | `add-openchoreo-core`, `add-osp-cli` |
  | RUB-T4 | Operator, here reconciliation (10) | Rubric: technical | `add-team-tenancy` |
  | RUB-T5 | UI (5) | Rubric: technical | `add-openchoreo-core` |
  | RUB-I1 | End-to-end workflow (15) | Rubric: integration | `add-capstone-demo` |
  | RUB-I2 | Components connected (10) | Rubric: integration | `add-capstone-demo` |
  | RUB-I3 | State consistent across interfaces (5) | Rubric: integration | `add-capstone-demo` |
  | RUB-U1 | Explains the architecture (10) | Rubric: understanding | `add-capstone-demo` |
  | RUB-U2 | Answers questions on design decisions (10) | Rubric: understanding | `add-capstone-demo` |

  The M8 checklist rows together are the course brief's Minimum Viable Capstone (an
  API, a new Gatekeeper policy, and an app released through an Argo Rollout that passes
  it, verified in the Rollouts dashboard and in Grafana).

### D17. Contract for later changes

The spec requirement "Contract for later changes" carries the binding part, so it
survives the archive. The details:

- **New tool:** add `<TOOL>_VERSION` (or `<TOOL>_VERSION_KEY`) and its checksum or commit
  key to `versions.env` (D5), one row in the `install-tools.sh` table, and the tool's name
  in `TOOLS_CHECK` (needed by `just check` or CI) or `TOOLS_SERVER` (needed by server
  recipes). Reuse the pins above rather than adding a second key.
- **Capability recipes:** a file `just/<capability>.just` and one `import` line in the
  root `justfile`. Flat `[verb]-[noun]` names; a capability group may sit beside
  `server` or `workstation`.
- **New server recipe:** `[group('server')]` (plus any capability group),
  `[positional-arguments]`, and the body `@scripts/on-server.sh {{ recipe_name() }} "$@"`
  with the script at `scripts/<capability>/<recipe>.sh`, or
  `@scripts/on-server.sh {{ recipe_name() }} --run <command> [fixed args] -- "$@"` when
  one script serves several recipes. `check-justfile` enforces the shape.
- **Scripts and tests:** `scripts/<capability>/` and `tests/<capability>/`, sourcing
  `scripts/lib/common.sh` and `scripts/lib/report.sh`. Missing helpers are added to
  `scripts/lib/` with a test, not redefined per capability.
- **New offline check:** a `check-<noun>` recipe added to `check`'s dependencies.
  CI picks it up with no workflow edit.
- **New CI job:** add it to `result.needs`. The ruleset does not change.
- **New uv project:** a Dependabot `uv` entry for its directory.
- **Documentation:** a README Layout line for new top-level folders, the README Roadmap
  row flipped to Done in the archiving pull request, the `docs/capstone.md` rows' Proof,
  the ADR index for any new ADR, and the masterplan's page 3 (Build roadmap) updated with
  `just export-diagrams` re-run.

### D18. Shared security workflow

`u-ways/oss-security-workflows` publishes `security.yml` with a single `Result` job, and
the build order puts it before this repository's changes. This change adopts it as a
requirement: `.github/workflows/security.yml`

- triggers on `pull_request` and `push` to `main`, with `permissions: {}` at the top;
- has one job `security` named "Security" that `uses:` the reusable workflow pinned by
  commit SHA with a `# vX.Y.Z` comment, granting exactly the permissions its README
  lists, each with a comment, and no `runs-on` or `timeout-minutes`;
- produces the check `Security / Result` (integration 15368), which `main.json` requires
  beside `Result`.

Caller inputs and exceptions (deviation, found by the first Security run on pull
request #2):

- `security-events: write` is granted although `upload-sarif` stays `false`: every scan
  job of the shared workflow declares it, and GitHub refuses the call at start-up when a
  called job asks for more than the caller grants.
- `licences-policy: .github/licences-policy.yaml` replaces the built-in grant policy with
  a copy of the v1.0.0 default whose only change is `ignore-packages: [yamllint]` (D7).
  Rejected: a dated `licences-exclusions` entry, which lapses within 366 days and turns
  `main` red with nothing changed, and `exclude-paths: tools`, which would also drop the
  CVE scan of `tools/uv.lock`. When the pin moves, the copy is compared with the new
  release's default policy.
- No secret is excluded by rule or path: there is no `.gitleaks.toml` and no
  `secrets-exclusions`. Example values in docs and specs use placeholders such as
  `<sha built by CI>`, because gitleaks' `generic-api-key` reads a literal hex tag after
  a name ending in `-api:` as a key assignment; the first run flagged one in
  add-osp-cli's design, which now uses a placeholder. `.gitleaksignore` holds one entry,
  pinned to commit `ca9a194` of this change's branch, which quoted that value while
  recording it; the branch could not be rewritten, and the squash merge keeps the commit
  off `main`, so the entry can be deleted afterwards.

It brings the secret scan (gitleaks), workflow linting and the other default scanners
into every pull request. If no release of the shared workflow exists when task 6.4 is
reached, the remaining local tasks go on, but the pull request is not opened for merge
until a release exists, and later changes wait, as the build order already assumes.
Adding a second, local secret
scanner instead would duplicate the shared workflow and leave `main` without the
security gate the project requires.

## Risks / Trade-offs

- **[Risk] The default `OSS_PLATFORM_SERVER=u-server` surprises other users.** →
  Mitigation: the preflight error says exactly what to set, and README and `.env.example`
  show `local`.
- **[Risk] A first sync to a server that already holds files deletes ignored ones.** →
  Mitigation: `--delete-after` (verified). The remote copy is disposable by design: all
  state lives in the cluster.
- **[Risk] A long server recipe blocks the next one for up to 15 minutes, then fails
  with 75.** → Mitigation: the message names the cause; that is the intended
  serialisation, since two cluster operations at once are worse.
- **[Risk] The owner's token can still merge past a red check through the raw merge
  API.** GitHub's documentation says a pull-request bypass actor can merge a pull
  request past the rules, and `gh pr merge --admin` is only a client switch. →
  Mitigation: merges go through `just merge-pr`, `AGENTS.md` forbids raw merge calls,
  and `diff-rulesets` lists every bypass on `main` for a week. Task 10.6 records what
  GitHub reports for a red pull request.
- **[Risk] A mistaken publish cannot be undone.** Immutable releases lock the tag and
  assets for everyone. → Mitigation: publishing is a deliberate recipe run by the owner;
  a mistake is fixed by the next release.
- **[Risk] The pinned actionlint does not know `ubuntu-26.04`.** → Mitigation:
  `.github/actionlint.yaml` lists it (verified to make actionlint pass); the same list
  is the runner allowlist.
- **[Risk] The shared security workflow is not released in time.** → Mitigation: the
  build order puts it first; otherwise this change waits at task 6.4 (D18).
- **[Risk] The copied licence policy drifts from the shared workflow's default.** A
  later release may change its default allow list while the copy stays put. →
  Mitigation: the file's header names its source and says to compare it whenever the
  caller's pin moves (a Dependabot pull request).
- **[Risk] Generated examples trip the secret scan.** Later changes (the `osp` plan
  output and its fixtures) print `<app>-api:<40-hex>` image references, which gitleaks'
  `generic-api-key` flags. → Mitigation: committed examples use placeholders; a change
  that must commit such a value adds a narrow `.gitleaks.toml` allowlist (with
  `[extend] useDefault = true`, so the default rules stay on) in its own reviewed design.
- **[Risk] OpenSpec validation of other in-flight changes fails CI for this change.** →
  Mitigation: that is intended. The spec pull request that lands every change folder is
  validated with `--strict` before it merges.
- **[Trade-off] Manual bumps for `versions.env`.** Dependabot cannot parse it. A
  quarterly review issue, or Renovate once it can be installed, covers this; out of scope.
- **[Trade-off] Strict required checks.** Queued pull requests need a branch update, and
  CI reruns before merge; `merge-pr` does the update and asks for a re-run.
- **[Trade-off] Old tool versions accumulate in the store.** Nothing prunes them
  automatically, because another checkout may use them; deleting
  `~/.local/share/oss-platform/tools` is safe and costs one download per tool.

## Migration Plan

1. Build everything on a branch. `just install-tools` and `just check` pass on the
   workstation.
2. Run `just setup-server` from the workstation to prove delegation, bootstrap just on
   the server and create `~/oss-platform` and the `~/.local/bin` links.
3. Push and open the pull request. CI runs `Check`, `Result` and `Security / Result`.
4. Once those are green, run `just apply-repo-settings` and `just apply-rulesets`, then
   `just diff-rulesets` (exit 0). Archive the change in the pull request, then merge it
   with `just merge-pr`, through the ruleset.
   As built, the settings and rulesets were applied while `Security / Result` was still
   red, so that the merge-guard drill (task 10.6) could run. Until this pull request
   merges, `main` requires a check that only a branch carrying `security.yml` can
   produce, so every fix for it lands in this pull request, and no other pull request
   (Dependabot's included) can merge before it.
5. Rollback: `gh api -X DELETE repos/u-ways/oss-platform/rulesets/<id>` per managed
   ruleset, and restore merge settings in the web UI. Immutable releases can be switched
   off with `DELETE repos/u-ways/oss-platform/immutable-releases`, but releases already
   published stay immutable. Revert the squash commit for files. On the server,
   `rm -rf ~/oss-platform ~/.local/share/oss-platform ~/.local/state/oss-platform` and
   the dangling `~/.local/bin` links.

## Open Questions

- Should the `Result` gate move to `ubuntu-slim` to save runner start-up time? This is
  deferrable: it changes one label in the workflow and in `.github/actionlint.yaml`, and
  no spec.
