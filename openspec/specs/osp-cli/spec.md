# osp-cli Specification

## Purpose

`osp` is the developer command-line interface of oss-platform. It lists team files
offline and uses the workstation Teams API to request creation or removal of empty
teams and show live status. It creates an app repository from the FastAPI template,
records and transfers ownership, and registers the app with OpenChoreo so it appears
in the portal and runs in `development`. It also lists apps, validates descriptors
and diagnoses the workstation's access to GitHub and the platform.

## Requirements

### Requirement: Installation as a uv tool

`osp` SHALL be a uv project in the repository's `cli/` directory that requires Python 3.14 and installs as a uv tool
from that subdirectory, exposing exactly one executable named `osp`. `osp --version` SHALL print the package version
followed by where it was installed from: the git ref and commit for a git install, or `editable` for a checkout.

#### Scenario: Install from the repository

- **WHEN** a developer runs `uv tool install --python 3.14 "git+https://github.com/u-ways/oss-platform@v0.4.0#subdirectory=cli"`
- **THEN** `osp --version` prints `osp <version> (git v0.4.0 <first 12 hex characters of the commit>)` on stdout
  and exits 0

#### Scenario: Install from a checkout

- **WHEN** a developer runs `just install-osp` in a checkout of this repository
- **THEN** `osp --help` lists the command groups `team`, `app`, `validate` and `doctor`, `osp --version` ends with
  `(editable)`, and both exit 0

### Requirement: Command surface

`osp` SHALL provide exactly these commands: `team list`, `team create`, `team delete`,
`app create`, `app list`, `app owner set`, `validate` and
`doctor`. Every command SHALL accept `--help`, `--format table|json` and `-v/--verbose` (repeatable).

#### Scenario: Every leaf command has help

- **WHEN** `osp <command> --help` runs for each of the eight commands
- **THEN** each prints its usage, options and an example on stdout and exits 0

#### Scenario: Unknown command

- **WHEN** a developer runs `osp app delete orders-api`
- **THEN** stderr names the invalid choice, stdout is empty and the exit code is 2

### Requirement: Data on stdout in table or JSON format

`osp` SHALL write command results only to stdout, as a human-readable table by default or as exactly one JSON
document with `--format json`. Table output SHALL contain no ANSI colour codes when stdout is not a terminal.

#### Scenario: JSON output parses

- **WHEN** `osp team list --format json` runs with three valid team files
- **THEN** stdout parses as a JSON array of three objects with the keys `name`, `displayName`, `namespace`,
  `project` and `codeowners`, and stderr contains no team rows

#### Scenario: Plain table when piped

- **WHEN** `osp app list` writes to a pipe
- **THEN** stdout contains a header row and one row per app and no ANSI escape sequences

### Requirement: Fixed JSON documents

Each command's JSON document SHALL have one fixed shape that other tools can rely on: an array of objects for
`app list` and offline `team list`, and an object for the other commands including `team list --live`. Keys SHALL be camelCase and
a key SHALL be present even when its value is `null` or empty.

#### Scenario: App list document

- **WHEN** `osp app list --format json` runs
- **THEN** stdout is an array whose objects have exactly the keys `app`, `team`, `namespace`, `project`,
  `componentType`, `repository`, `registered` (`true`, `false` or `null` when unknown) and `environments` (the
  environments where the app is Ready)

#### Scenario: Doctor document

- **WHEN** `osp doctor --format json` runs
- **THEN** stdout is an object with `checks`, an array of objects with the keys `name`, `status`, `detail` and
  `hint`, and `ok`, a boolean that is `true` exactly when no check has status `fail`

#### Scenario: Validate document

- **WHEN** `osp validate --format json` runs
- **THEN** stdout is an object with `diagnostics` (objects with `severity`, `file`, `line` and `message`) and the
  counts `teams`, `apps`, `errors` and `warnings`

#### Scenario: Run document

- **WHEN** `osp app create` or `osp app owner set` runs with `--format json`, with or without `--dry-run`
- **THEN** stdout is an object with the keys `app`, `team`, `namespace`, `project`, `dryRun`, `steps` (objects with
  `marker`, `action`, `kind`, `target`, `detail` and `result`) and `links`

#### Scenario: Live team list document

- **WHEN** `osp team list --live --format json` succeeds
- **THEN** stdout is the API document with `mode`, `session`, `target`, `revision`, `hash`, `version`,
  `observedAt`, `controller`, `teams` and `operation` (null before the first request)
- **AND** each team has a name, namespace, revision, phase, reason, deletion eligibility, identity
  and observed resources

#### Scenario: Team write document

- **WHEN** a team create or delete succeeds with `--format json`, including a dry run
- **THEN** the document has `name`, `namespace`, `phase`, `reason`, `diff`, `dryRun` and `revision`

### Requirement: Logs on stderr

`osp` SHALL write logs only to stderr: short `level: message (key=value ...)` lines when stderr is a terminal, one
JSON object per line otherwise, each carrying `level`, `event` and a per-invocation `run_id`. The default threshold
SHALL be warning, `-v` info and `-vv` debug; `OSP_LOG_FORMAT=pretty|json` overrides detection and `NO_COLOR`
disables colour.

#### Scenario: JSON log lines when not a terminal

- **WHEN** `osp team list -v` runs with stderr redirected to a file
- **THEN** every line in that file is a JSON object with the keys `level`, `event` and `run_id`, and all lines share
  one `run_id`

#### Scenario: Forced pretty format

- **WHEN** `OSP_LOG_FORMAT=pretty NO_COLOR=1 osp doctor -v` runs with stderr redirected
- **THEN** every stderr line starts with `info:`, `warning:`, `error:` or `hint:` and none contains an ANSI escape
  sequence

### Requirement: Failures end with one error record

A command that fails after argument parsing SHALL end its stderr output with one log record of level `error` and
event `osp.failed` that names the failed step and carries an optional hint. In pretty format it SHALL render as an
`error:` line followed by a `hint:` line; in JSON format as one object with a `hint` field. Argument parsing errors
SHALL stay plain text, because they occur before logging starts.

#### Scenario: Failure record in JSON

- **WHEN** GitHub rejects the repository creation during `osp app create orders-api --team payments` with stderr
  redirected
- **THEN** the last stderr line is a JSON object with `level` `error`, `event` `osp.failed` and `step`
  `repository`, and the exit code is 1

#### Scenario: Failure record in a terminal

- **WHEN** the same failure happens with `OSP_LOG_FORMAT=pretty`
- **THEN** stderr ends with an `error:` line naming the `repository` step and a `hint:` line

### Requirement: Secrets never appear in output or arguments

`osp` SHALL NOT write GitHub or OpenChoreo tokens, client secrets or Authorization headers to stdout, stderr or
any file, at any verbosity, and SHALL NOT pass tokens as command-line arguments to child processes.

#### Scenario: Debug logs stay clean

- **WHEN** `osp app list -vv` runs with `OSP_OPENCHOREO_TOKEN` and `GH_TOKEN` set to known test values and an `occ`
  configuration file that holds a known `clientSecret`
- **THEN** none of those values appears anywhere in stdout or stderr

#### Scenario: Token passed by environment

- **WHEN** `osp` invokes the `gh` executable
- **THEN** the GitHub token is supplied through the child's `GH_TOKEN` environment variable and appears in none of
  its arguments

### Requirement: Tokens go only to an OpenChoreo API

Before sending a token, `osp` SHALL fetch `/.well-known/oauth-protected-resource` from the API URL without
credentials and SHALL send the token only when the reply is JSON that carries `resource`, `authorization_servers`
and `openchoreo_security_enabled`. Otherwise it SHALL send nothing further to that URL and exit 1.

#### Scenario: API URL is not OpenChoreo

- **WHEN** the API URL points at a local service that answers the metadata path with HTTP 404 or with HTML
- **THEN** no request to it carries an `Authorization` header, stderr names the URL and suggests
  `just open-tunnels openchoreo`, and the exit code is 1

### Requirement: Exit codes

`osp` SHALL exit 0 on success, including when nothing needed changing; 1 on any failure (an error from GitHub,
GHCR or OpenChoreo, a denied permission, a failed check, a validation error or a timeout); and 2 on a usage error,
which covers unparseable arguments and argument values that break the naming rules, detected before any network
call.

#### Scenario: Invalid app name is a usage error

- **WHEN** a developer runs `osp app create Orders_API --team payments`
- **THEN** stderr explains the naming rule, the exit code is 2 and no GitHub or OpenChoreo request is made

#### Scenario: Remote failure

- **WHEN** GitHub rejects the repository creation during `osp app create orders-api --team payments`
- **THEN** the exit code is 1 and the final error record names the `repository` step

### Requirement: Team files are read from the platform checkout

`osp` SHALL read teams from the `teams/*.yaml` files of an oss-platform checkout, located by `--platform-dir`, then
`OSP_PLATFORM_DIR`, then the nearest ancestor of the working directory that contains both `teams/` and
`cli/pyproject.toml`. It SHALL fail with exit 1 and a hint when no checkout is found.

#### Scenario: Checkout found from a subdirectory

- **WHEN** `osp team list` runs from `docs/` inside a checkout with no flag or variable set
- **THEN** it reads the teams of that checkout's `teams/` directory

#### Scenario: No checkout

- **WHEN** `osp team list` runs outside any checkout with `OSP_PLATFORM_DIR` unset
- **THEN** stderr suggests `--platform-dir` or `OSP_PLATFORM_DIR` and the exit code is 1

### Requirement: Names derived from a team

`osp` SHALL derive from a team's `name` the names the team-tenancy contract publishes: namespace `team-<name>`,
team project `<name>` of type `team-project`, pipeline `default`, portal owner `group:default/team-<name>`, and
each `codeowners` handle prefixed with `@`, in file order. The repository's `catalog-info.yaml` SHALL get the
template's owner form `group:default/<name>`.

#### Scenario: Names for the payments team

- **WHEN** `teams/payments.yaml` declares `name: payments` and `codeowners: [u-ways]`
- **THEN** `osp` targets namespace `team-payments` and project `payments`, sets the Component owner
  `group:default/team-payments`, writes the catalogue owner `group:default/payments` and the `CODEOWNERS` rule
  `* @u-ways`

### Requirement: Team listing

Without `--live`, `osp team list` SHALL print every team in the checkout, sorted by name, with its name, display name, namespace,
project and code owners, using only local files.

#### Scenario: Three teams listed

- **WHEN** the checkout declares the teams `platform`, `payments` and `catalogue`
- **THEN** stdout lists `catalogue`, `payments` and `platform` in that order with the namespaces `team-catalogue`,
  `team-payments` and `team-platform` and their code owners, and the exit code is 0

#### Scenario: Live list is unavailable

- **WHEN** `osp team list --live` cannot reach the workstation Teams API or the source is unavailable
- **THEN** it exits 1 with an actionable hint on stderr and no offline fallback

### Requirement: App creation inputs

`osp app create` SHALL accept a name of 3 to 40 characters made of lowercase letters, digits and single hyphens,
starting with a letter and not ending with a hyphen, that is neither a team name nor a reserved repository name
(`oss-platform`, `fastapi-app-template`, `oss-security-workflows`); a `--team` that names a known team; an optional
one-line `--description` of at most 160 characters after folding; and `--visibility public|private` (default
`public`).

#### Scenario: Unknown team

- **WHEN** a developer runs `osp app create orders-api --team billing` and no team `billing` exists
- **THEN** stderr lists the known team names, nothing is created and the exit code is 1

#### Scenario: Reserved name

- **WHEN** a developer runs `osp app create oss-platform --team payments`
- **THEN** the exit code is 2 and no request is made

#### Scenario: App named after a team

- **WHEN** a developer runs `osp app create payments --team payments`
- **THEN** stderr says that app names must differ from team names, the exit code is 2 and no request is made

#### Scenario: Multi-line description is folded

- **WHEN** `--description` contains line breaks and repeated spaces
- **THEN** the repository description sent to GitHub is a single line with single spaces

### Requirement: GitHub identity is checked first

Before any app change, and in an app dry run, `osp` SHALL confirm that the GitHub token it will use belongs to the owner
account, taking `GH_TOKEN` when set and otherwise the owner account's existing `gh` login, and SHALL stop with exit 1
when it does not.

#### Scenario: Token for another account

- **WHEN** `GH_TOKEN` belongs to the account `someone-else` and `osp app create orders-api --team payments` runs
- **THEN** no GitHub or OpenChoreo change is made, stderr names both logins and suggests unsetting `GH_TOKEN` or
  using `gh auth token --user u-ways`, and the exit code is 1

### Requirement: Repository creation from the template

`osp app create` SHALL create `<owner>/<name>` from `u-ways/fastapi-app-template` with the `gh` CLI without switching
the active `gh` account. An existing repository SHALL be adopted only when it was generated from that template.

#### Scenario: New repository

- **WHEN** `u-ways/orders-api` does not exist
- **THEN** `osp` creates it once from the template with the requested visibility and description, and reports the
  step as `created`

#### Scenario: Foreign repository with the same name

- **WHEN** `u-ways/orders-api` exists but was not generated from the template
- **THEN** `osp` changes nothing, the error names the repository and the exit code is 1

#### Scenario: Active gh account untouched

- **WHEN** the workstation's active `gh` account is a different account
- **THEN** every GitHub request runs as the owner account and no `gh auth switch` or `gh auth login` is invoked

#### Scenario: Repository hidden from the token

- **WHEN** `gh repo create` reports that the name already exists but reading the repository still returns 404
- **THEN** `osp` stops after one attempt with a hint about the token's repository access, and the exit code is 1

### Requirement: Template bootstrap wait

After the repository exists, `osp app create` SHALL wait until the template bootstrap has finished on the default
branch, meaning the `BOOTSTRAP` workflow file is gone and `catalog-info.yaml` names the app, polling until
`--timeout` (default 300 seconds) expires, and SHALL stop as soon as the bootstrap workflow run fails.

#### Scenario: Bootstrap finishes

- **WHEN** the bootstrap commit lands on the default branch while `osp` is polling
- **THEN** `osp` continues with the claim step

#### Scenario: Bootstrap run fails

- **WHEN** the repository's `BOOTSTRAP` workflow run concludes with a failure while `osp` is polling
- **THEN** `osp` stops at once, the error includes that run's URL and the exit code is 1

#### Scenario: Bootstrap times out

- **WHEN** the bootstrap has not finished within the timeout
- **THEN** stderr says which condition is still unmet and that re-running the same command resumes, and the exit
  code is 1

### Requirement: Repository claim by topic

`osp` SHALL treat an app repository as claimed by a team only when it carries the topic `team-<team>`, SHALL set
the topics `oss-platform-app` and `team-<team>` before writing ownership files, and `osp app create` SHALL refuse a
repository claimed by another team.

#### Scenario: Different team on re-run

- **WHEN** `u-ways/orders-api` carries the topic `team-payments` and `osp app create orders-api --team catalogue`
  runs
- **THEN** nothing changes, stderr points to `osp app owner set` and the exit code is 1

#### Scenario: Resume after bootstrap with the template's default owner

- **WHEN** a bootstrapped repository has no `team-*` topic and `catalog-info.yaml` still names the template's
  default owner `group:default/platform`, and `osp app create orders-api --team payments` runs
- **THEN** the topics become `oss-platform-app` and `team-payments` and the ownership step writes
  `group:default/payments`

### Requirement: Ownership recorded in the app repository

`osp` SHALL record the owning team in the app repository: `catalog-info.yaml` `spec.owner` set to
`group:default/<team>` with the `github.com/project-slug` annotation, and the first rule of `.github/CODEOWNERS`
being `*` with the team's code owners, inserted after any leading comments when no such rule exists.

#### Scenario: Records written in one commit

- **WHEN** a freshly claimed repository still carries the template's owner and code owners
- **THEN** `osp` writes both files in a single commit on the default branch

#### Scenario: Records already correct

- **WHEN** both files already match the team
- **THEN** `osp` makes no commit and reports the step as `unchanged`

#### Scenario: Team-owned content preserved

- **WHEN** `catalog-info.yaml` has comments and extra keys and `CODEOWNERS` has further path rules
- **THEN** after the update those comments, keys and rules are unchanged and only `spec.owner`, the slug annotation
  and the `*` rule differ

#### Scenario: Default rule inserted first

- **WHEN** `CODEOWNERS` has a comment block and the rule `/docs/ @docs-writer` but no `*` rule
- **THEN** `* @u-ways` is inserted after the comment block and before `/docs/ @docs-writer`, so the path rule still
  wins for `/docs/`

### Requirement: Ownership commits honour branch rules

`osp` SHALL read the rules that apply to the default branch and, when they require a pull request, SHALL commit the
ownership change to the branch `osp/ownership-<team>`, open a pull request, wait for its required checks and
squash-merge it; otherwise it SHALL commit directly to the default branch.

#### Scenario: Direct commit without a pull-request rule

- **WHEN** no rule on the default branch requires a pull request
- **THEN** the ownership change is one commit made directly on the default branch and no pull request is opened

#### Scenario: Pull request when the branch requires one

- **WHEN** the default branch requires pull requests
- **THEN** `osp` makes no direct commit to it, opens a pull request from `osp/ownership-<team>`, squash-merges it
  after its required checks pass, and the default branch gains exactly one commit

#### Scenario: Failed check stops the merge

- **WHEN** a required check on that pull request fails
- **THEN** the pull request stays open and unmerged, the error includes its URL and the exit code is 1

### Requirement: Only osp's own ownership changes are merged

`osp` SHALL merge only a pull request from the branch `osp/ownership-<team>` of the app repository itself, only
while its head is the commit `osp` checked and it changes nothing but the ownership records, and, when the default
branch requires status checks, only after they have reported and passed.

#### Scenario: Pull request from a fork is never merged

- **WHEN** an open pull request from another repository uses the branch name `osp/ownership-<team>`
- **THEN** `osp` merges nothing, the error names that pull request, and the exit code is 1

#### Scenario: Required checks must report

- **WHEN** the default branch requires status checks and none has reported on the pull request when the wait ends
- **THEN** the pull request stays open and unmerged and the exit code is 1

### Requirement: Permissions are checked before changes

Before any GitHub or OpenChoreo change, `osp app create` and `osp app owner set` SHALL ask the OpenChoreo API whether
the caller may perform every action the run needs in each namespace and project it touches, and SHALL stop with
exit 1 when any is denied. A permission error returned later SHALL name the denied action.

#### Scenario: Caller lacks rights in the team namespace

- **WHEN** the caller may not create Components in `team-payments` and `osp app create orders-api --team payments`
  runs
- **THEN** no GitHub or OpenChoreo change is made, the error names `team-payments` and `component:create`, and the
  exit code is 1

#### Scenario: Denied during a step

- **WHEN** the OpenChoreo API answers 403 to the Workload update during a run
- **THEN** the run stops, the hint names `workload:update` and the namespace, and the exit code is 1

### Requirement: Registration with OpenChoreo

`osp app create` SHALL register the app as a Component named after it in the team project of `team-<team>`, of
ClusterComponentType `deployment/rollout-service`, with automatic deployment, the annotation
`backstage.io/owner: group:default/team-<team>` and the label `app.kubernetes.io/managed-by: osp`. It SHALL set a
`port` parameter only when the type's schema declares one. `osp` SHALL NOT create, change or delete Projects.

#### Scenario: Component registered in the team project

- **WHEN** registration succeeds for `orders-api` owned by `payments`
- **THEN** the API holds Component `orders-api` in `team-payments` with project `payments`, component type
  `ClusterComponentType` `deployment/rollout-service`, `autoDeploy` true, no `port` parameter (the type takes port 8080
  from the Workload's `http` endpoint), the owner annotation and the label, and no request to a Project endpoint other than reads was made

#### Scenario: Missing team namespace or project

- **WHEN** `team-payments` or its project `payments` does not exist, or the project has no `development` binding
  within 60 seconds
- **THEN** `osp` registers nothing, the hint names `just apply-teams` and `just show-team-status`, and the exit code is 1

### Requirement: Only osp-managed resources are changed

`osp` SHALL update or delete only Components and Workloads labelled `app.kubernetes.io/managed-by: osp`. A resource
with the expected name but without that label SHALL be reported as a blocking error, in a dry run too.

#### Scenario: Name collides with an unmanaged Component

- **WHEN** Component `orders-api` exists in `team-payments` without the label and `osp app create orders-api --team
  payments` runs
- **THEN** nothing in OpenChoreo changes, the error names `team-payments/orders-api`, and the exit code is 1

### Requirement: Published and pullable image

Before writing the Workload, `osp app create` SHALL wait until the CI run for the default branch's head commit has
succeeded with its image-publishing job, and SHALL then confirm that `ghcr.io/<owner>/<name>:<commit-sha>` can be
pulled anonymously.

#### Scenario: CI failure stops the run

- **WHEN** the CI run for the head commit concludes with a failure
- **THEN** no Workload is created or changed, the error includes the run's URL and the exit code is 1

#### Scenario: Successful run without a published image

- **WHEN** the CI run for the head commit succeeded but its publishing job was skipped
- **THEN** no Workload is created or changed, the error names the run and the skipped job, and the exit code is 1

#### Scenario: Private package stops before the Workload

- **WHEN** CI published the image but an anonymous pull of `ghcr.io/u-ways/orders-api:<sha>` is denied
- **THEN** no Workload is created or changed, the error explains that new packages are private, gives the package
  settings URL and says that re-running resumes, and the exit code is 1

### Requirement: First deployment to development

`osp app create` SHALL create or update the Workload `<name>-workload` with the published image, the endpoints and
environment of the repository's `workload.yaml` (one HTTP endpoint on port 8080 when absent), the identity settings
the service needs when `workload.yaml` does not set them, and the commit provenance, then wait until the
`<name>-development` release binding is Ready on that image.

#### Scenario: Deployed to development

- **WHEN** the image is pullable and the release binding becomes Ready on it
- **THEN** `osp` prints a summary with the repository URL, the portal URL and each step's result, and exits 0

#### Scenario: Identity settings supplied

- **WHEN** the repository's `workload.yaml` sets no `OIDC_*` variables
- **THEN** the Workload's container environment carries `OIDC_ISSUER` `http://thunder.openchoreo.localhost:8180`,
  `OIDC_AUDIENCE` equal to the app name and `OIDC_JWKS_URL`, and its source names the commit, branch and repository

#### Scenario: Development not Ready shows the cause

- **WHEN** the development binding is not Ready within the timeout and the app's pod reports `CrashLoopBackOff`
- **THEN** stderr shows the binding's last condition message and the pod reason `CrashLoopBackOff`, and the exit
  code is 1

### Requirement: Development follows the default branch

Re-running `osp app create <name> --team <team>` for an app the team already owns SHALL put the default branch's
current head commit in `development`: it SHALL wait for that commit's image and update the Workload to it.

#### Scenario: New commit reaches development

- **WHEN** a new commit lands on the default branch of `orders-api` and `osp app create orders-api --team payments`
  runs again
- **THEN** the repository, claim, ownership and registration steps report `unchanged`, the Workload image becomes
  `ghcr.io/u-ways/orders-api:<new sha>`, the development binding is Ready on it and the exit code is 0

### Requirement: Dry-run plans

With `--dry-run`, `osp app create` and `osp app owner set` SHALL only read state and print one row per intended
change, marked `+` for create, `!` for change and `-` for delete, followed by a count line; or `No changes.` when
everything already matches. A plan that cannot run SHALL list its blocking errors and exit 1.

#### Scenario: Plan for a new app

- **WHEN** `osp app create orders-api --team payments --dry-run` runs and nothing exists yet
- **THEN** stdout shows `+` rows for the repository, topics, ownership records, component and workload and a `!`
  row for the manual package visibility check, no mutating request is made and the exit code is 0

#### Scenario: Plan for a converged app

- **WHEN** the same dry run runs after a successful creation and the head commit is unchanged
- **THEN** stdout says `No changes.` and the exit code is 0

#### Scenario: JSON plan

- **WHEN** the dry run uses `--format json`
- **THEN** stdout is one JSON object with a `steps` array whose items carry `marker`, `action`, `kind`, `target`
  and `detail`

#### Scenario: Plan for a transfer

- **WHEN** `osp app owner set orders-api --team catalogue --dry-run` runs for an app of `payments`
- **THEN** stdout shows `!` rows for the topics and ownership records, `+` rows for the Component and Workload in
  `team-catalogue`, `-` rows for the Workload and Component in `team-payments`, and nothing changes

### Requirement: Idempotent, resumable runs

Every step of `osp app create` and `osp app owner set` SHALL check the real state before acting and keep no local
state, so re-running the same command after success changes nothing while the default branch's head commit is
unchanged, and re-running after a failure or timeout continues from the first step that is not yet done.

#### Scenario: Second run changes nothing

- **WHEN** `osp app create orders-api --team payments` runs again after succeeding and the head commit is unchanged
- **THEN** every step reports `unchanged`, no mutating request is made and the exit code is 0

#### Scenario: Resume after a timeout

- **WHEN** a first run timed out waiting for CI and the same command runs after CI has succeeded
- **THEN** the repository, claim, ownership and registration steps report `unchanged` and only the workload and
  deployment steps act

### Requirement: App listing

`osp app list` SHALL merge the owner's repositories that carry the topic `oss-platform-app` with the Components
labelled `app.kubernetes.io/managed-by: osp` in every team namespace the caller can read, showing app, team,
namespace, project, repository, registration and the environments where it is Ready, filtered by `--team` when given.

#### Scenario: Registered app

- **WHEN** `orders-api` has a repository and a Component that is Ready in `development`
- **THEN** its row shows team `payments`, project `payments`, registered `yes` and deployed `development`

#### Scenario: Half-created app is visible

- **WHEN** a repository has the topic but no Component exists
- **THEN** its row shows registered `no`

#### Scenario: Filter by team

- **WHEN** `osp app list --team catalogue` runs
- **THEN** only apps owned by `catalogue` are listed

#### Scenario: Unreadable namespace is a warning

- **WHEN** the caller may not read Components in `team-catalogue`
- **THEN** stderr warns that `team-catalogue` was not readable, the apps of other teams are listed, rows for
  `catalogue` repositories show registered `unknown`, and the exit code is 0

### Requirement: Ownership transfer

`osp app owner set <app> --team <team>` SHALL update the repository records (topics, `catalog-info.yaml`,
`CODEOWNERS`) to the new team and move the registration to the new team's namespace and project: create the Component
and Workload there with the current image and settings, wait until its development binding is Ready, then delete the
old Workload and Component.

#### Scenario: Transfer between teams

- **WHEN** `orders-api` moves from `payments` to `catalogue`
- **THEN** the repository records name `catalogue`, Component `orders-api` exists in `team-catalogue` with project
  `catalogue` and owner `group:default/team-catalogue`, no osp-managed `orders-api` remains in `team-payments`, and the
  exit code is 0

#### Scenario: Transfer is idempotent

- **WHEN** the same transfer runs again
- **THEN** every step reports `unchanged` and the exit code is 0

#### Scenario: Old registration kept until the new one is Ready

- **WHEN** the new `development` binding does not become Ready within the timeout
- **THEN** the old Component and Workload still exist, the exit code is 1 and re-running resumes the transfer

### Requirement: Transfer guards

`osp app owner set` SHALL refuse to move an app that has a release binding in any environment other than
`development`, and SHALL require that the caller may create Components and Workloads in the new namespace and delete
them in the old one, before changing anything.

#### Scenario: Promoted app refused

- **WHEN** the app has a release binding in `staging` or `production`
- **THEN** nothing changes, the error names those environments and points to the documented platform migration,
  and the exit code is 1

#### Scenario: Transfer denied by permissions

- **WHEN** the caller may not create Components in `team-catalogue`
- **THEN** no repository record, topic or OpenChoreo resource changes, the hint names `component:create` in
  `team-catalogue`, and the exit code is 1

### Requirement: Offline validation

`osp validate [--app-dir DIR]` SHALL check, without network access, the team fields `osp` reads and, when an app
directory is given or the working directory holds `catalog-info.yaml`, that app's `catalog-info.yaml`, `CODEOWNERS`
and `workload.yaml`, printing `ERROR|WARNING <file>:<line> <message>` diagnostics and a summary line.

#### Scenario: Valid descriptors

- **WHEN** all descriptors are valid
- **THEN** stdout says `No errors or warnings in N team(s) and M app descriptor(s).` and the exit code is 0

#### Scenario: Owner is not a known team

- **WHEN** `catalog-info.yaml` line 12 sets `spec.owner: group:default/billing` and no team `billing` exists
- **THEN** stdout contains `ERROR catalog-info.yaml:12` naming the unknown team and the exit code is 1

#### Scenario: Duplicate team name

- **WHEN** two team files declare the same name
- **THEN** both files are reported with their lines and the exit code is 1

#### Scenario: Default rule not first

- **WHEN** the first rule of `CODEOWNERS` is `/docs/ @docs-writer`, or a second `*` rule exists
- **THEN** stdout contains an `ERROR` with that line and the exit code is 1

#### Scenario: Warnings alone pass

- **WHEN** the only finding is a `CODEOWNERS` default rule whose owners differ from the team's code owners
- **THEN** a `WARNING` is printed and the exit code is 0

### Requirement: Doctor checks

`osp doctor` SHALL run read-only checks and print one row per check with status `ok`, `warn` or `fail` and a fix
hint: `gh` and `occ` versions, GitHub login and template access, the platform checkout and teams, ssh reachability
of the server, the API URL and tunnel, API identity, health and version, OpenChoreo authentication, and the caller's
access to each team namespace.

#### Scenario: Tunnel closed

- **WHEN** nothing listens on the API tunnel's local port
- **THEN** the tunnel check is `fail` with the hint `just open-tunnels openchoreo`, and the exit code is 1

#### Scenario: Tunnel on IPv4 only

- **WHEN** the API host name resolves to `::1` and then `127.0.0.1` and only `127.0.0.1:8180` accepts connections
- **THEN** the tunnel check is `ok` and its detail names `127.0.0.1:8180`

#### Scenario: API URL on a reserved port

- **WHEN** the API URL's port is one of the reserved workstation ports, such as 8080
- **THEN** the API URL check is `fail`, names the port and the registry's port 8180, and no token is sent

#### Scenario: Team access shown

- **WHEN** the caller may create Components in `team-payments` only
- **THEN** the access rows show `write` for `team-payments` and `none` or `read` for the other teams

#### Scenario: Everything healthy

- **WHEN** every check passes
- **THEN** every row is `ok` and the exit code is 0

#### Scenario: Version drift only warns

- **WHEN** the only finding is an `occ` version other than `OPENCHOREO_VERSION` in the checkout's `versions.env`
- **THEN** that row is `warn` and the exit code is 0

### Requirement: OpenChoreo authentication

`osp` SHALL use `OSP_OPENCHOREO_TOKEN` when set, and otherwise the credential of the current context of an existing
`occ login`, read-only, with the API URL taken from `OSP_OPENCHOREO_URL`, then that context, then the platform
default on the registry's gateway port. An expired token SHALL be refreshed by running `occ` once; if no valid
token results, `osp` SHALL exit 1 with a hint to run `just login-occ`.

#### Scenario: Explicit token wins

- **WHEN** `OSP_OPENCHOREO_TOKEN` is set and an `occ` login also exists
- **THEN** API requests carry the explicit token

#### Scenario: occ login reused

- **WHEN** only an unexpired `occ` credential exists
- **THEN** API requests carry that credential's token and the `occ` configuration file is not modified by `osp`

#### Scenario: No credential

- **WHEN** neither a token variable nor an `occ` login exists and the API reports security enabled
- **THEN** no write request is made, stderr suggests `just login-occ` and the exit code is 1

### Requirement: Offline test suite

`osp`'s automated tests SHALL run without network access, without `gh` or `occ` installed and without a cluster,
using fakes for GitHub, GHCR and the OpenChoreo API, and SHALL include at least one test per scenario in this
specification.

#### Scenario: Tests pass offline

- **WHEN** `just test-cli` runs on a machine with networking disabled and neither `gh` nor `occ` on `PATH`
- **THEN** all tests pass and branch coverage of `cli/src` is at least 90%

### Requirement: Publish HTTP endpoint schemas

For each HTTP endpoint with a `schemaFile` in `workload.yaml`, `osp app create` SHALL read the
repository-relative file at the same commit as the image and descriptor and include it in the
Workload as an inline OpenAPI schema. It SHALL reject invalid paths and missing files before
writing the Workload.

#### Scenario: Publish a referenced definition

- **WHEN** the `http` endpoint references `docs/api/openapi.json`
- **THEN** the created or updated Workload identifies `spec.endpoints.http.schema` as OpenAPI
  and its `content` holds the document from that commit

#### Scenario: Invalid or missing reference

- **WHEN** the reference is absolute, escapes the repository or points to a missing file
- **THEN** `osp` reports the invalid reference and exits with code 1 without writing the Workload

#### Scenario: No definition supplied

- **WHEN** an HTTP endpoint omits `schemaFile`
- **THEN** its Workload endpoint has no `schema` field

### Requirement: Team requests

`osp team create NAME --display-name TITLE --codeowner HANDLE` (repeatable owner) and
`osp team delete NAME --confirm NAME` SHALL use the local Teams API of the selected checkout,
without GitHub or OpenChoreo credentials. Both MUST support `--dry-run`, never prompt and
report the diff, phase and next action. Deletion MUST bind to the observed revision.

#### Scenario: Both clients see the same creation

- **WHEN** a valid empty team is created through `osp` with two code owners
- **THEN** the portal and `osp team list --live` show the same phase and namespace and the
  new file has both bare handles in order

#### Scenario: Confirmed deletion

- **WHEN** a user omits confirmation or supplies a different team name
- **THEN** the CLI rejects the request without issuing a delete

#### Scenario: Preview and rejection

- **WHEN** a user previews a valid create or delete
- **THEN** only the proposed change is shown and a blocked operation exits non-zero with a hint

### Requirement: Team publication guidance

When `osp doctor` or app registration suggests publishing team files, the hint SHALL
direct the user to check status and have the operator inspect the plan and publish
only from updated `main` after review and merge. The CLI MUST NOT publish for them.

#### Scenario: A local team has no namespace yet

- **WHEN** a developer runs `osp doctor` or tries to register an app for a team
  that exists locally but has yet to be published
- **THEN** the publication hint names `just show-team-status`, review and merge,
  `just plan-teams` and `just apply-teams` from updated `main`
- **AND** a caller who needs fresh access is told to wait for membership reconciliation
  and refresh the token, accounting for `OSP_OPENCHOREO_TOKEN` taking precedence

#### Scenario: A project has the wrong type

- **WHEN** the team's project exists with a type other than `team-project`
- **THEN** registration directs the caller to the operator's `project-type-mismatch`
  guidance and does not suggest republishing the team
