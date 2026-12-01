# Proposal: add the osp developer CLI

## Why

The platform has a golden path (FastAPI template, security workflow, OpenChoreo environments, guardrails, canary
delivery), but a developer still has to stitch it together by hand: generate a repository, fix its ownership files,
log in to the portal, and create a Component and a Workload in the right team namespace and project. The capstone
also asks for a command-line interface next to the portal. `osp` gives developers one short, predictable command
for the whole path, run from their own workstation with their own GitHub and OpenChoreo logins, and makes
ownership a first-class, transferable fact.

## What Changes

- Add `osp`, a small Python 3.14 CLI built as a uv project in `cli/`, installed on the workstation with
  `uv tool install` from this repository's `cli/` subdirectory (or editable from a checkout with `just install-osp`).
- Commands:
  - `osp team list`: the teams declared as code in `teams/*.yaml`, with the names the platform derives from them.
  - `osp app create <name> --team <team> [--description] [--visibility public|private] [--dry-run] [--timeout]`:
    create `u-ways/<name>` from `u-ways/fastapi-app-template` with the local `gh` login (the owner account's token,
    never switching the active account), wait for the template bootstrap, claim the repository for the team
    (topics), record the owning team in `catalog-info.yaml` and `CODEOWNERS`, register the app as a Component of
    type `deployment/rollout-service` in the team's project (`team-<team>` namespace, project `<team>`) with the
    owner annotation for the portal, check that CI published an anonymously pullable image, create the Workload and
    wait until the app runs in `development`. Re-running it after a new commit on the default branch moves
    `development` to that commit's image.
  - `osp app list [--team]`: apps known to GitHub and OpenChoreo, with project, registration and deployment state.
  - `osp app owner set <app> --team <team> [--dry-run]`: transfer ownership everywhere it is recorded; under the
    one-namespace-per-team model this always moves the app to the new team's namespace.
  - `osp validate [--app-dir]`: offline checks of the team fields `osp` reads and of an app repository's
    descriptors, with `file:line` diagnostics.
  - `osp doctor`: read-only checks of tools, GitHub and OpenChoreo authentication and permissions, the ssh tunnel
    and cluster reachability, each with a fix hint.
- One consistent user experience on every command: data on stdout, logs on stderr (pretty in a terminal, JSON lines
  otherwise, `-v`/`-vv`, `OSP_LOG_FORMAT`), `--format table|json` with a fixed JSON document per command, exit codes
  0 success / 1 failure / 2 usage, dry-run plans marked `+` create, `!` change, `-` delete, and idempotent re-runs
  that resume an interrupted run. There is no state machine and no local state file: every step checks the real
  state, then acts.
- OpenChoreo access goes through the OpenChoreo REST API on the control-plane gateway port from the foundation's
  port registry (8180), over the existing ssh `-L` tunnel. Authentication reuses the upstream `occ login` session
  (PKCE for people, client credentials for automation); `osp` never stores credentials, sends a token only to an
  endpoint that identifies itself as an OpenChoreo API, and checks the caller's permissions before changing
  anything.
- just recipes in `just/osp-cli.just` (`format-cli`, `lint-cli`, `typecheck-cli`, `test-cli`, `check-cli` wired into
  `just check`, `install-osp`, `run-osp`, `install-desk-tools`), a user guide `docs/osp-cli.md`, ADRs for the
  registration and authentication decisions, and the capstone map rows for the CLI.
- An offline test suite with in-memory fakes for `gh`, GHCR and the OpenChoreo API (ruff, mypy strict, pytest with a
  coverage floor).

## Capabilities

### New Capabilities

- `osp-cli`: the developer command-line interface on the workstation: command surface and installation, output,
  logging and exit-code conventions, team and app listing, app creation from the template, ownership records and
  transfer, OpenChoreo registration, authentication and permission checks, dry-run plans, idempotent re-runs,
  validation and doctor checks.

### Modified Capabilities

None. `repository-workflow` already treats every uv project's `pyproject.toml` and `uv.lock` as a named pin
exception and requires a Dependabot `uv` entry for each, so `cli/` only adds a line to the `versions.env` header
and a `/cli` Dependabot entry.

`osp` also consumes, without changing them, contracts owned by other capabilities: team files and derived names
(`team-tenancy`), the OpenChoreo API, ThunderID issuer, `occ` clients and login recipe (`platform-core`), the port
registry, tunnels, reserved workstation ports and the occ pin (`platform-foundation`), the golden-path component
type `deployment/rollout-service` (`progressive-delivery`), and the template's bootstrap, CI, image, port and
descriptor conventions (the `fastapi-app-template` repository).

## Out of scope

- Promotion, releases, canary promote/abort and rollback (portal, `occ` and the `progressive-delivery` recipes).
- Deleting apps (a manual owner action), creating or editing teams (a teams-as-code pull request), managing
  identity-provider users, groups or role bindings.
- Moving an app that is already bound beyond `development` to another team (a platform migration, documented).
- Opening or closing ssh tunnels (`just open-tunnels` and `just open-portal` own that; `osp doctor` only checks them).
- Applying repository rulesets to app repositories (the template's `just configure-repository`, run by the owner).
- Changing GHCR package visibility (only possible in the GitHub web UI; `osp` detects it and explains the fix).
- A built-in OAuth login flow, standalone binaries, PyPI publishing, shell completion and `--format github`.
- GitHub organisation teams and team repository permissions: the owner is a personal account, so `CODEOWNERS` lists
  user handles taken from the team file.

## Impact

- New code: `cli/` (uv project `osp-cli`, console script `osp`), `cli/tests/`, `just/osp-cli.just`,
  `docs/osp-cli.md`, ADRs in `docs/adr/`.
- Changed files: root `justfile` (imports `just/osp-cli.just`; `check` gains `check-cli`), `versions.env` (a
  workstation tool group `TOOLS_DESK="occ"` and the CLI's Python pin exceptions; no new version keys),
  `.github/dependabot.yml` (a `uv` entry for `/cli`), `README.md` (Layout, roadmap and a short "Developer CLI"
  section), the Proof cells of the CLI rows of `docs/capstone.md` (`AREA-5`, `RUB-T3`), `AGENTS.md` (the safe `osp` verbs for agents).
- Runtime dependencies on the workstation: Python 3.14, uv (0.13.10 through the recipes; 0.12.6 or later for a
  direct `uv tool install`), `gh` 2.40 or later, `occ` at `OPENCHOREO_VERSION` (1.3.3), ssh to the server. Python
  dependencies: `httpx` and `ruamel.yaml` (exact pins); dev: `ruff`, `mypy`, `pytest`, `pytest-cov`, with ruff
  and mypy at the versions `add-team-tenancy` already pinned in the shared `tools/` project.
- External systems: GitHub (repository creation, contents, topics, branch rules, pull requests and Actions runs
  through the owner's token), GHCR (anonymous pull check only), and the OpenChoreo API v1
  (`/api/v1/namespaces/{ns}/projects|projectreleasebindings|components|workloads|componentreleases|releasebindings`
  and `/api/v1/authz/evaluates`).
- Public references: OpenChoreo v1.3 docs (CLI reference, external CI, Backstage entity ownership, catalog sync,
  namespace management, authorization) at https://openchoreo.dev/docs/, the OpenChoreo API spec
  `openapi/openchoreo-api.yaml` and the default roles in `install/helm/openchoreo-control-plane/values.yaml` at tag
  v1.3.3 of https://github.com/openchoreo/openchoreo, the GitHub REST and GraphQL API docs (repository contents,
  topics, rules for a branch, pull requests, Actions runs, `createCommitOnBranch`), GitHub's "Configuring a
  package's access control and visibility" page, RFC 9728 (OAuth protected resource metadata) and PEP 610
  (`direct_url.json`).
