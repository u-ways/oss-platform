# The osp developer CLI

`osp` takes a developer from nothing to a running app in `development` with one command: it creates
the app's repository from [`u-ways/fastapi-app-template`](https://github.com/u-ways/fastapi-app-template),
records the owning team, registers the app with OpenChoreo in the team's project and waits until it
runs. It also creates, lists and removes empty teams through the workstation Teams API,
lists apps, moves an app between teams, checks descriptors offline and diagnoses the workstation.

App commands use your GitHub and OpenChoreo logins. Team requests use a private local
socket. The CLI keeps no state. The Teams companion records pending changes and checks
the live state on each retry. See the [CLI specification](../openspec/specs/osp-cli/spec.md),
[ADR 014](adr/014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md),
[ADR 015](adr/015-register-each-app-as-a-component-in-its-teams-project.md) and the
[ADR 017 lab exception](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md).

## Before you begin

Start in a checkout of this repository on the workstation. For team commands alone,
install the tools with `just install-tools` and follow [Request a team change](#request-a-team-change).
For app commands or a full demo rehearsal, complete the following checks.

1. `just install-tools` installs the pinned check tools, uv included.
2. Log in to GitHub with the owner account (`gh auth login`). `osp` reads that account's token with
   `gh auth token --user u-ways` and never switches the active `gh` account, so another account may
   stay active. gh 2.40 or later is needed.
3. `just install-desk-tools` installs the pinned `occ` (the version in `versions.env`) into
   `~/.local/bin`.
4. Open the tunnels in another terminal: `just open-tunnels openchoreo` (the API and portal), or
   `just open-portal` (also the observer and the apps gateway).
5. `just login-occ` signs you in to OpenChoreo in the browser; `osp` reuses that login.
6. `just run-osp doctor` checks the workstation from this checkout, even before you install `osp`.

Your identity needs membership of a team's group (`team-<team>`, listed as `members` in
`teams/<team>.yaml`) to register apps for that team.

## Install

From a checkout, as an editable install that follows your working tree and holds every dependency to the
version in `cli/uv.lock` (the versions CI tested):

```bash
just install-osp
osp --version    # osp 0.1.0 (editable)
```

From the repository without a checkout (uv 0.12.6 or later), at a tag or a full commit SHA, never a branch name:

```bash
uv tool install --python 3.14 "git+https://github.com/u-ways/oss-platform@<tag-or-sha>#subdirectory=cli"
osp --version    # osp 0.1.0 (git <ref> <commit>)
```

This path does not read `cli/uv.lock`: `httpx` and `ruamel.yaml` are exact pins, but their own dependencies and
the `uv_build` backend resolve from PyPI at install time. For the locked versions, check out the same ref and run
`just install-osp`.

`just run-osp <arguments>` runs it from the checkout without installing it. Remove it with
`uv tool uninstall osp-cli`; apps already created stay valid.

## Commands

| Command | Does |
| --- | --- |
| `osp team list` | Offline list from `teams/*.yaml` with namespace, project and code owners |
| `osp team list --live` | Published teams, outstanding requests and current reconciliation status |
| `osp team create <name> --display-name <title> --codeowner <handle>` | Request one empty team with default quota. Repeat `--codeowner` for each bare handle |
| `osp team delete <name> --confirm <name>` | Request removal of the same empty team at its observed revision |
| `osp app create <name> --team <team>` | Repository, ownership, registration and the first deployment to `development` |
| `osp app list [--team <team>]` | Apps known to GitHub and OpenChoreo, registration and Ready environments |
| `osp app owner set <app> --team <team>` | Move an app to another team: records and registration |
| `osp validate [--app-dir <dir>]` | Offline checks of the team files and an app's descriptors |
| `osp doctor` | Read-only checks of tools, logins, tunnel, API and team access |

Every command takes `--format table|json`, `-v`/`-vv` and `--platform-dir`, written after the
command: `osp app list --format json -v`. `osp <command> --help` shows an example.

`--platform-dir` selects the checkout, followed by `OSP_PLATFORM_DIR` and then the nearest
checkout. Plain `osp team list` reads its files, including unpublished edits. The live list
and both team writes use that checkout's Teams API. A local team can appear in the offline
list before the controller has received its declaration.

### List teams

```bash
osp team list
```

```text
NAME       DISPLAY NAME  NAMESPACE       PROJECT    CODEOWNERS
catalogue  Catalogue     team-catalogue  catalogue  @u-ways
payments   Payments      team-payments   payments   @u-ways
platform   Platform      team-platform   platform   @u-ways
```

### Request a team change

Start on a branch based on updated `main`. Run `just serve-teams` in a private terminal
and leave it running. Use `just run-osp` in place of `osp` below to run from the checkout.
The signed-in portal [links to a paired Teams view](team-tenancy.md#team-journey).
The CLI reaches the same API through an owner-only socket under
`~/.local/state/oss-platform/teams/`. No browser pairing, GitHub token or OpenChoreo
login is sent by these commands. The workstation needs its normal server connection.

```bash
osp team list --live --format json
osp team create billing --display-name Billing --codeowner u-ways --dry-run
osp team create billing --display-name Billing --codeowner u-ways
```

Both writes show the namespace, phase, next action and one-file diff. A dry run validates
the proposal without editing or publishing. **Awaiting review** means the local file has
changed. Follow the [review and publication steps](team-tenancy.md#team-journey).
After publication, refresh the live list until the team is **Ready**. To remove it,
start a new branch from updated `main` in the same checkout while the team is still empty.

```bash
osp team delete billing --confirm billing --dry-run
osp team delete billing --confirm billing
```

The exact name is required even for a preview. The CLI reads the live revision and
binds the request to that team. Removal also needs review and publication. **Deleting**
lasts until the recorded cells and team resources are gone. A repeated request returns
the observed result. A stale revision, unavailable inventory or blocked change fails
with a hint on stderr. The CLI never prompts or silently falls back to local files.

Only the [explicitly authorised lab](demo-script.md#team-walkthrough) can publish
`demo-orbit` and its removal directly. Check `mode` and `target` with
`osp team list --live --format json`. The table shows name, namespace, phase and reason.

### Create an app

```bash
osp app create orders-api --team payments --description "Orders API" --dry-run
```

```text
Plan for orders-api (team payments, namespace team-payments, project payments):
+ create  repository  u-ways/orders-api                  from u-ways/fastapi-app-template, public
+ set     topics      u-ways/orders-api                  oss-platform-app, team-payments
+ commit  ownership   u-ways/orders-api                  owner group:default/payments; CODEOWNERS * @u-ways
+ create  component   team-payments/orders-api           deployment/rollout-service, project payments, port 8080
! check   package     ghcr.io/u-ways/orders-api          manual: make the package public after its first publish
+ create  workload    team-payments/orders-api-workload  ghcr.io/u-ways/orders-api:<sha built by CI>
Plan: 5 to create, 1 to change, 0 to delete. Waits: bootstrap, CI image, development.
```

`+` creates, `!` changes, `-` deletes. Without `--dry-run` the same command acts, step by step:

1. **preflight**: your GitHub token belongs to the owner, the API identifies itself as OpenChoreo,
   your OpenChoreo login is valid and you may do everything the run needs in `team-<team>`. Nothing
   changes before this passes.
2. **repository**: `u-ways/<name>` from the template (an existing repository is adopted only when it
   was generated from the template).
3. **bootstrap**: waits for the template's one-time bootstrap commit (up to 300 s).
4. **topics**: `oss-platform-app` and `team-<team>` claim the repository for the team.
5. **ownership**: one commit sets `spec.owner: group:default/<team>` in `catalog-info.yaml` and the
   team's code owners on the first `*` rule of `.github/CODEOWNERS`; comments and other rules stay.
   When the default branch requires pull requests, the commit goes through a pull request
   `osp/ownership-<team>` that is squash-merged once its required checks pass. `osp` merges only its own
   branch's pull request, only at the commit it checked and only when it changes nothing but these two
   files; it stops if a pull request from a fork uses the same branch name, and it treats required checks
   that never report as not passed.
6. **team project**: the team's namespace, project and `development` binding exist.
7. **component**: the Component `<name>` of type `deployment/rollout-service` in the team project,
   with automatic deployment, the portal owner `group:default/team-<team>` and the label
   `app.kubernetes.io/managed-by: osp`. After the catalogue refreshes, the Component's owner
   link opens the [team Group](team-tenancy.md#portal-team-owners). ThunderID supplies membership.
8. **CI image**: waits until CI on the head commit succeeded and its `Publish` job pushed
   `ghcr.io/u-ways/<name>:<commit>` (up to 1200 s; CI is dispatched once if no run appears in 120 s).
9. **package**: the image can be pulled anonymously.
10. **workload**: the Workload `<name>-workload` with that image, the endpoints and environment of
    the repository's `workload.yaml`, the identity settings (`OIDC_ISSUER`, `OIDC_AUDIENCE`,
    `OIDC_JWKS_URL`) when `workload.yaml` does not set them, and the commit as its source.
    For HTTP endpoints with a `schemaFile`, `osp` also [publishes the API definition](#publish-an-api-definition).
11. **development**: waits until `<name>-development` is Ready on that image (up to 600 s), counting
    only a Ready condition that the binding's controller reported after the change.

`--timeout SECONDS` overrides the limit of every wait, including the ownership pull request's checks.
The summary lists each step's result (`created`, `updated`, `unchanged`, `waited 2m14s`) and the
repository, CI and portal links:

```text
orders-api (team payments, namespace team-payments, project payments):
STEP          TARGET                                RESULT
preflight     team-payments/payments                unchanged
repository    u-ways/orders-api                     created
bootstrap     u-ways/orders-api                     waited 25s
topics        u-ways/orders-api                     updated
ownership     u-ways/orders-api                     updated
team project  team-payments/payments                unchanged
component     team-payments/orders-api              created
CI image      ghcr.io/u-ways/orders-api:<commit>    waited 6m30s
package       ghcr.io/u-ways/orders-api             unchanged
workload      team-payments/orders-api-workload     created
development   team-payments/orders-api-development  waited 45s
repository: https://github.com/u-ways/orders-api
ci: https://github.com/u-ways/orders-api/actions/runs/<id>
portal: http://openchoreo.localhost:8180/catalog/team-payments/component/orders-api
next: clone u-ways/orders-api and run its configure-repository recipe to apply the template's rulesets
```

**Make the package public once.** GitHub creates a new container package as private, and only the
web UI can change that. The first run therefore stops at the package step with the package's
settings URL (`https://github.com/users/u-ways/packages/container/<name>/settings`): set the
visibility to public there, then run the same command again; it resumes at the package step.
`OSP_PULL_CHECK=warn` turns this stop into a warning for runs that place the image in the cluster
another way.

**Apply the repository rules.** `osp` does not apply the template's rulesets. Clone the new
repository and run its `configure-repository` recipe (the template's documented step). From then on
`osp` makes ownership changes through pull requests automatically.

### Publish an API definition

The portal lists components under **Catalog** and their API definitions under **APIs**.
An HTTP endpoint can serve requests without an API entry. To publish one, set `schemaFile`
on the endpoint in `workload.yaml`, as the FastAPI template does.

```yaml
endpoints:
  - name: http
    type: HTTP
    port: 8080
    visibility: [external]
    schemaFile: docs/api/openapi.json
```

Commit the OpenAPI document at that path relative to the repository root. `osp app create`
embeds the document in the Workload from the same commit as the image. Omitting `schemaFile`
leaves the endpoint without a schema.

For an existing app that already has both files, rerun registration with the updated CLI.
No new app commit is needed. Preview the changes first and check the image and ownership
before applying them.

```bash
osp app create orders-api --team payments --dry-run
osp app create orders-api --team payments
```

Once the portal syncs, look for the endpoint under **APIs**.

### Deploy a new commit to development

Run the same command again after a commit lands on the default branch:

```bash
osp app create orders-api --team payments
```

The repository, topics, ownership and component steps report `unchanged`; `osp` waits for the new
commit's image, updates the Workload, and OpenChoreo's automatic deployment moves `development` to
the new release, which `osp` waits for. Staging and production belong to the progressive-delivery
recipes, the portal and `occ` (see [`docs/progressive-delivery.md`](progressive-delivery.md)).

### List apps

```bash
osp app list --team payments
```

```text
APP         TEAM      NAMESPACE      PROJECT   REGISTERED  DEPLOYED     REPOSITORY
orders-api  payments  team-payments  payments  yes         development  https://github.com/u-ways/orders-api
```

`REGISTERED` is `yes`, `no` (a repository with the topic but no Component yet: re-run
`osp app create`) or `unknown` (you may not read that team's namespace; `osp` warns on stderr).

### Move an app to another team

```bash
osp app owner set orders-api --team catalogue --dry-run
```

```text
Plan for orders-api (team payments -> catalogue):
! set     topics     u-ways/orders-api                   team-payments -> team-catalogue
! commit  ownership  u-ways/orders-api                   owner group:default/catalogue
+ create  component  team-catalogue/orders-api           deployment/rollout-service, project catalogue
+ create  workload   team-catalogue/orders-api-workload  ghcr.io/u-ways/orders-api:<commit>
- delete  workload   team-payments/orders-api-workload
- delete  component  team-payments/orders-api
Plan: 2 to create, 2 to change, 2 to delete. Waits: development.
```

Every team has its own namespace, so a transfer is a move: `osp` updates the topics and ownership
files, creates the Component and Workload in the new team's project with the image now running,
waits until the new `development` binding is Ready, and only then deletes the old Workload and
Component (OpenChoreo removes their bindings and releases). A transfer needs rights in both teams'
namespaces: a member of both groups, a platform engineer or the admin.

**Promoted apps do not move with osp.** An app with a release binding in `staging` or `production`
is refused, because moving it would drop those deployments. Moving one is a platform migration: a
platform engineer records the production release (see [`docs/progressive-delivery.md`](progressive-delivery.md)),
moves the app with `osp app owner set` once its staging and production bindings are removed,
then promotes the recorded release again in the new team's namespace.

### Validate descriptors

```bash
osp validate                                # the team files osp reads
osp validate --app-dir ../orders-api        # and an app repository's descriptors
```

It checks the team fields `osp` reads (name rule, file name, display name, code owner handles,
duplicates; full validation is `just validate-teams`), and an app's `catalog-info.yaml` (the owner is
a known team), `.github/CODEOWNERS` (one `*` rule, first; its owners match the team: a `WARNING`
otherwise) and `workload.yaml`.

For each HTTP `schemaFile`, `osp validate` checks that the path is relative to the app repository,
contains no `..` segments and points to a readable UTF-8 file with non-blank content. It does
not validate OpenAPI syntax. Registration stops before writing the Workload if the reference
is invalid or the file is missing or empty.

Findings read `ERROR|WARNING <file>:<line> <message>`. Any `ERROR` exits 1.

### Diagnose the workstation

```bash
osp doctor
```

One row per check, `ok`, `warn` or `fail`, with a hint: `gh`, the GitHub login, the template, the
platform checkout, `occ`, ssh to the server, the API URL (never a reserved workstation port), the
tunnel, the API's identity, health and version, your OpenChoreo login (subject and expiry, never the
token) and your access to each team (`write`, `read` or `none`). Any `fail` exits 1.

## Environment variables

Flags win over variables, and variables over defaults. There is no configuration file.

| Variable | Default | Meaning |
| --- | --- | --- |
| `OSP_GITHUB_OWNER` | `u-ways` | The account that owns app repositories |
| `OSP_TEMPLATE_REPO` | `u-ways/fastapi-app-template` | The template new repositories come from |
| `OSP_PLATFORM_DIR` | the nearest checkout | The oss-platform checkout with `teams/` (also `--platform-dir`) |
| `OSP_OPENCHOREO_URL` | occ's current context, else `http://api.openchoreo.localhost:8180` | The OpenChoreo API (the port is the registry's `openchoreo` row) |
| `OSP_OPENCHOREO_TOKEN` | the current occ login | A bearer token for scripts; never logged |
| `OSP_PORTAL_URL` | `http://openchoreo.localhost:8180` | The portal, for links |
| `OSP_COMPONENT_TYPE` | `deployment/rollout-service` | The ClusterComponentType apps register as |
| `OSP_PULL_CHECK` | `fail` | `warn` turns a private package into a warning |
| `OSP_APP_OIDC_ISSUER` | `http://thunder.openchoreo.localhost:8180` | `OIDC_ISSUER` for apps whose `workload.yaml` does not set it |
| `OSP_APP_OIDC_JWKS_URL` | `<issuer>/oauth2/jwks` | `OIDC_JWKS_URL` likewise |
| `OSP_LOG_FORMAT` | `pretty` in a terminal, else `json` | The stderr log format |
| `OSS_PLATFORM_SERVER` | `u-server` | The ssh host `osp doctor` checks (shared with the recipes) |
| `OSS_WORKSTATION_RESERVED_PORTS` | the foundation's list | Ports the API URL must not use |
| `GH_TOKEN` | the owner's `gh` login | A GitHub token; it must belong to the owner |
| `NO_COLOR`, `FORCE_COLOR` | unset | Colour off, or on without a terminal |

## Output, logs and exit codes

| Stream or code | What |
| --- | --- |
| stdout | Results only: a table, or one JSON document with `--format json` |
| stderr | Logs: `level: message (key=value)` in a terminal, one JSON object per line otherwise, each with `level`, `event` and the run's `run_id` |
| `-v`, `-vv` | Info and debug logs (the default shows warnings and errors) |
| last stderr record of a failure | `error` with event `osp.failed`, the failed `step` and a `hint` |
| exit 0 | Success, including when nothing needed changing |
| exit 1 | Any failure: GitHub, GHCR or OpenChoreo, a denied permission, a failed check, a validation error, a timeout |
| exit 2 | A usage error: bad arguments, or a name that breaks a naming rule, found before any network call |

The JSON documents have fixed shapes. Tokens, client secrets and authorisation headers
are excluded at every verbosity.

| Command | Document |
| --- | --- |
| `team list`, `app list` | Array of results |
| `team list --live` | `{mode, session, target, revision, hash, version, observedAt, controller, teams, operation}` |
| `team create`, `team delete` | `{name, namespace, phase, reason, diff, dryRun, revision}` |
| `app create`, `app owner set` | `{app, team, namespace, project, dryRun, steps, links}` |
| `validate` | `{diagnostics, teams, apps, errors, warnings}` |
| `doctor` | `{checks, ok}` |

The live `session` is a correlation identifier. `revision` at the top level identifies
the checkout commit. Each row carries the team's own revision, namespace UID, phase,
reason, access, group, cells and deletion eligibility. `operation` is null before a
request. Timestamps are Unix seconds. The browser's pairing token is separate.

## Troubleshooting

For an unpublished team or membership, inspect `just show-team-status` first. Follow the
[review and publication process](../teams/README.md#adding-changing-or-removing-a-team).
`just apply-teams` publishes the whole folder. Never run it from a checkout with
pending edits or during [lab recovery](team-tenancy.md#approved-lab-and-recovery).

| Symptom | Likely cause | Action |
| --- | --- | --- |
| `Teams API is unavailable` | No companion in this checkout | Check `--platform-dir`, then start `just serve-teams` there |
| `cannot reach the OpenChoreo API` | The tunnel is closed | `just open-tunnels openchoreo`, then `osp doctor` |
| `does not identify itself as an OpenChoreo API` | Something else listens on the API's port, or `OSP_OPENCHOREO_URL` is wrong | Close it, or unset the variable; no token was sent |
| `no valid OpenChoreo credential` | No occ login, or it expired and occ could not refresh it | `just login-occ` |
| `permission denied in team-<team>` | Your group lacks the requested access | Check the denied actions. Request any missing membership through a pull request for `teams/<team>.yaml` |
| `permission denied` for every action of a team you are in | Membership is pending or your token predates it | Confirm group reconciliation with the operator. Refresh `OSP_OPENCHOREO_TOKEN` if set, or unset it and run `just login-occ` |
| Team project has the wrong type | The controller leaves that project alone | Ask the operator to check [`project-type-mismatch`](team-tenancy.md#troubleshooting-by-outcome) |
| `an open pull request from another repository uses osp's branch name` | Someone opened a fork pull request from `osp/ownership-<team>` | Close it (osp did not open it); re-run |
| `changes more than the ownership records` | Something else was pushed to `osp/ownership-<team>` | Remove those changes from the branch, or close the pull request; re-run |
| `the GitHub token belongs to ...` | `GH_TOKEN` is another account's | Unset `GH_TOKEN`, or set it from `gh auth token --user u-ways` |
| Bootstrap run failed or timed out | The template's first-run workflow failed or is slow | Open the run's link; re-run the same command once it is fixed |
| `the CI run ... concluded failure` | The default branch does not build | Fix it with a pull request; re-run |
| `cannot be pulled anonymously` | The package is still private | Make it public in its settings (link in the hint); re-run |
| `CrashLoopBackOff` after the identity settings | The service exits on start, often a wrong `OIDC_*` value | Check the Workload's env and the pod's logs (portal or `occ`) |
| `ImagePullBackOff` | The image is private or missing | Make the package public; check the tag |
| `exceeded quota` on the Component | The team reached `quota.components` | Delete an unused app, or raise the quota in the team file |
| `namespace team-<team> or its project ... does not exist` | The team awaits review, publication or reconciliation | Check `osp team list --live` and `just show-team-status`. Retry registration once the team is Ready |
| `claimed by team <other>` | Another team owns the repository | `osp app owner set <app> --team <team>` |
| `exists but is not managed by osp` | A Component or Workload of that name was made by hand | Pick another name, or remove it |
