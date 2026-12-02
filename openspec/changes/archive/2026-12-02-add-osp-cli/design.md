# Design: osp developer CLI

## Context

See `proposal.md` for the motivation and `specs/osp-cli/spec.md` for the required behaviour. This document fixes
how `osp` is built.

Facts that shape the approach (checked on 2026-12-01 unless marked otherwise):

- **Workstation.** Ubuntu 26.04 with Python 3.14.7, uv 0.12.6, just 1.56.0 and gh 2.102.0; no kubectl or helm. It
  reaches the server only over ssh; every platform UI and API is an `ssh -L` tunnel to a port bound to `127.0.0.1`
  on the server. The server never holds GitHub credentials. Recipes run the pinned tools from `versions.env` first
  on `PATH` (uv 0.13.10 from `TOOLS_CHECK`).
- **GitHub.** `gh` can hold several accounts. The repositories belong to the personal account `u-ways`, whose token
  is available with `gh auth token --user u-ways` without switching the active account. A personal account has no
  GitHub teams, so `CODEOWNERS` can only name users. GitHub's "Configuring a package's access control and
  visibility" page says a new container package of a personal account is private, a package linked to a
  repository inherits its access permissions but not its visibility, and visibility changes only in the web UI.
  Anonymous GHCR checks behave as expected: for a public package `https://ghcr.io/token?scope=repository:<o>/<n>:pull`
  and the manifest `HEAD` both answer 200; for a missing or private package the token request answers 403.
- **Ports and tunnels** (`platform-foundation`). The control-plane gateway is published on **8180** on the
  workstation, the server and the load balancer (registry row `openchoreo` in `platform/foundation/ports.tsv`).
  8080 is a reserved workstation port (`OSS_WORKSTATION_RESERVED_PORTS`; default 8080, 8085, 18080, 18888, 2222, 4317,
  4318, 3333, 631) that no registry row may use. `just open-tunnels [names...]` forwards `127.0.0.1:<port>` (IPv4
  only) per registry row; `just open-portal` (`platform-core`) is `just open-tunnels openchoreo observer apps`.
  On this workstation `api.openchoreo.localhost` resolves to `::1` first, then `127.0.0.1`.
- **OpenChoreo v1.3.3** (`platform-core`; API spec `openapi/openchoreo-api.yaml` at tag v1.3.3). The API is served
  at `http://api.openchoreo.localhost:8180`, the portal at `http://openchoreo.localhost:8180` and ThunderID issues
  tokens as `http://thunder.openchoreo.localhost:8180`, with the same URLs inside the cluster (CoreDNS hairpin).
  The API offers create, read, update and delete for `components` and `workloads`, reads for `projects`,
  `projectreleasebindings`, `componentreleases` and `releasebindings` (plus
  `releasebindings/{name}/k8sresources/tree|events`), cursor pagination, a `labelSelector` filter and
  `POST /api/v1/authz/evaluates`, whose `subject_context` defaults to the caller.
  `GET /.well-known/oauth-protected-resource` (RFC 9728, no credentials) returns `resource`,
  `authorization_servers`, `openchoreo_security_enabled` and the client configuration `occ login` uses.
  `just login-occ` (`platform-core`) points `occ` at the API and runs the PKCE login with the public client
  `openchoreo-cli`; `occ login --client-credentials` serves automation. occ keeps contexts and tokens in
  `~/.openchoreo/config` and refreshes an expired token on use under the lock `~/.openchoreo/.token.lock`
  (`internal/occ/cmd/config/storage.go`).
- **Default roles** (`install/helm/openchoreo-control-plane/values.yaml` at v1.3.3). `developer` has
  `project:view`, `component:view|create|update|delete`, `workload:view|create|update|delete`,
  `releasebinding:view|create|update` and `componentrelease:view|create`, but no `project:create|update|delete` and
  no `releasebinding:delete`. `cluster-reader` covers only cluster-scoped kinds. `platform-engineer` and `admin`
  can create Projects.
- **Teams** (`team-tenancy`). Team files are flat: `name`, `displayName`, `codeowners` (bare GitHub handles), and
  optional `description`, `members`, `quota`; unknown fields are rejected. Derived names: namespace `team-<name>`,
  team project `<name>` of ClusterProjectType `team-project` with one ProjectReleaseBinding per environment,
  DeploymentPipeline `default`, portal owner `group:default/team-<name>` (the Group the portal syncs from the
  ThunderID group `team-<name>`). An admission policy rejects any Project in a
  team namespace whose type is not `team-project`, and the project type is immutable. Each team group gets the
  `developer` role in its own namespace and `cluster-reader` cluster-wide. Apps register as Components in the team
  project. The cluster reads a snapshot that `just apply-teams` publishes, not the working tree. Seeded teams:
  `platform`, `payments`, `catalogue`, all with `codeowners: [u-ways]`.
- **Deployment model.** A Component plus a Workload yields an immutable ComponentRelease; release bindings are
  named `<component>-<environment>` and report a `Ready` condition. With `autoDeploy: true` the component
  controller builds a release once a Workload exists and, whenever the release hash changes (a new image, for
  example), creates a new ComponentRelease and points the first environment's binding at it
  (`internal/controller/component/controller.go`, `handleAutoDeploy`). The ComponentRelease snapshots only the
  Workload's template spec, and the template context exposes only `container{image,command,args}` and `endpoints`
  (`internal/pipeline/component/context/types.go`), so Workload annotations never reach rendered objects.
- **Golden-path component type** (`progressive-delivery`). `deployment/rollout-service` renders a Deployment outside
  production and a canary Rollout in production, and derives the `commit-sha` annotation from a 40-hex image tag
  (or its `commitSha` parameter). It has no `port` parameter: the container port is the Workload's single HTTP
  endpoint's port. (Spike 1.2: the upstream `deployment/service` type of v1.3.3 declares no parameters either; `osp`
  still reads the type's schema, so a type that declares `port` gets it.)
- **Template** (`fastapi-app-template`, changes `rebuild-template` and `add-platform-integration`). The `BOOTSTRAP`
  workflow (`.github/workflows/BOOTSTRAP.yml`) runs on the first push of a generated repository, commits one
  verified commit `chore: bootstrap from fastapi-app-template` through the API, deletes itself and dispatches
  `CI.yml` on `main`. `CI.yml` has the jobs `Validate`, `Build`, `Security`, `Publish` and `Docs`; on commits
  before the bootstrap `Publish` is skipped but the run still succeeds. Images are `ghcr.io/<owner>/<repo>:<40-hex
  sha>`. The service listens on 8080, exposes `/health` and `/health/liveness`, and with `AUTH_ENABLED=true` (the
  default) exits when `OIDC_ISSUER` is missing. `catalog-info.yaml` starts with `spec.owner: group:default/platform`
  and `.github/CODEOWNERS` with comments and a first rule `* @<owner>`, which the template's `just check` requires.
  After generation the owner runs `just configure-repository`, which applies `Managed: Default Branch`: pull
  request required, signed commits, required checks (`Validate`, `Build`, `Security / Result`, `PR Title`), admin
  bypass in pull-request mode only.
- **Delivery split.** GitHub-hosted CI cannot reach the homelab API, so a new image only reaches OpenChoreo through
  the workstation: `osp app create` puts the default branch's head in `development` on every run, and
  `progressive-delivery` owns staging and production.

## Goals / Non-Goals

**Goals:**

- A small codebase (target under 2,500 lines of source) with two runtime dependencies, typed under mypy strict and
  fully testable offline through three ports (GitHub, GHCR, OpenChoreo).
- Every remote effect is check-then-act, so the same command converges whatever state it starts from.
- No surprise for the platform: `osp` acts with the caller's own OpenChoreo permissions, inside the team's own
  project, and only on resources it labelled itself.
- One obvious place for every assumption about other components (`cli/src/osp/settings.py` and
  `cli/src/osp/teams.py`).

**Non-Goals:**

- Owning any platform configuration. `osp` never touches `teams/`, Projects, Helm values, identity-provider clients
  or role bindings; it reads team files and calls public APIs.
- Hiding OpenChoreo. The portal and `occ` stay first-class; `osp` only automates the golden path's first mile.
- Supporting Windows. Linux is the target; macOS should work but is untested.

## Decisions

### D1. argparse rather than Typer

The CLI uses the standard library's `argparse` (Python 3.14 adds `suggest_on_error` and coloured help, both used).

- **Why:** no runtime dependency for the command layer, exit code 2 on usage errors is built in, nested
  sub-parsers cover `app owner set`, and help output is stable for tests. Each handler receives a small frozen
  dataclass built from the parsed namespace, which keeps mypy strict happy.
- **Typer 0.29.3** lost: it brings click, rich and shellingham, a rich exception renderer that must be disabled to
  keep stderr JSON-clean, and `Annotated` signatures whose benefit is small for six commands.
- **click 8.5.1** alone lost for the same dependency reason with less benefit than Typer.

Common options (`--format`, `-v`, `--platform-dir`) live on a parent parser attached to every leaf command, so they
are written after the command: `osp app list --format json -v`. Attaching them to the root parser as well was
rejected because argparse lets sub-parser defaults overwrite root values.

### D2. OpenChoreo REST API through the tunnel

`osp` calls the OpenChoreo API with `httpx` through the forward that `just open-tunnels openchoreo` opens (also
opened by `just open-portal`); the portal and the API share the control-plane gateway on the registry's port 8180.

- **`occ` as a subprocess for everything** lost: the v1.3 reference documents no machine-readable output for
  `occ component list`, so listing would mean parsing text, and error mapping would depend on occ's wording. `occ`
  stays the fallback for a call the REST API cannot make (spike 1.2 found none).
- **kubectl over ssh** lost: it bypasses OpenChoreo's authorisation and audit, needs cluster-admin credentials on
  the server for a developer action, and turns every call into an ssh round trip.
- **Applying CRs from the platform repository (GitOps)** lost for this change: apps are not declared in this
  repository, and the developer journey must not require a platform pull request. It stays possible later.

### D3. Authentication reuses `occ login`; tokens go only to a verified API; osp stores nothing

API URL, first match wins: `OSP_OPENCHOREO_URL`; the occ current context's control-plane URL;
`http://api.openchoreo.localhost:<port>` where `<port>` is the `desk` column of the `openchoreo` row in the
checkout's `platform/foundation/ports.tsv` (8180 when no checkout is found). One source of truth for the port.

Before the first authenticated request of a run, `osp` fetches `/.well-known/oauth-protected-resource` without
credentials. It sends a token only when the reply is JSON with `resource`, `authorization_servers` and
`openchoreo_security_enabled`; a `resource` whose origin (scheme, host and port) differs from the URL in use is a
warning (v1.3.3 names its MCP path, `http://api.openchoreo.localhost:8180/mcp`, so paths are not compared). Anything else (404, HTML,
a refused connection) fails the run before a token leaves the process, so a service that happens to listen on a
reserved port such as 8080 never sees it. When `openchoreo_security_enabled` is `false`, no token is needed.

Token, first match wins:

1. `OSP_OPENCHOREO_TOKEN` (an explicit bearer token for scripts).
2. The current context of `~/.openchoreo/config` (the only path occ v1.3.3 uses): its credential's `token`, read
   only. occ writes this file for both `occ login` (PKCE, a person) and `occ login --client-credentials`
   (automation).
3. If the token's `exp` claim (decoded without verification, 60-second margin) has passed, `osp` runs
   `occ namespace list` once, output discarded, timeout 30 seconds. occ refreshes an expired token on any
   authenticated command and writes it back under its own lock; `osp` then re-reads the file. If the token is
   still missing or expired, `osp` fails with the hint `just login-occ`.

Every token, refresh token and `clientSecret` value found in the occ file or the environment is registered with the
log-masking filter. Tokens travel only in the `Authorization` header, never in logs or argv.

- **A built-in PKCE flow** lost: about 150 lines of security-sensitive code duplicating upstream's supported login
  and a second token cache to protect.
- **Client credentials fetched from a cluster Secret over ssh** lost as the default: every action would run as one
  service account, so the portal and audit log would not show who did what, and team role bindings would not apply.
  It remains the documented automation path through `occ login --client-credentials`.

### D4. GitHub through the gh CLI with the owner account's token

All GitHub work runs the `gh` executable with an explicit `GH_TOKEN` in the child environment: the caller's
`GH_TOKEN` when set, else `gh auth token --user <owner>` (gh 2.40.0 or later). The active account is never
switched. Before any change, and in a dry run, `gh api user --jq .login` must return the owner; otherwise the run
stops and suggests unsetting `GH_TOKEN` or using `gh auth token --user <owner>`.

| Purpose | Invocation |
|---|---|
| Who am I | `gh api user --jq .login` |
| Repository facts | `gh api repos/{owner}/{name}` (`template_repository.full_name`, `default_branch`, `html_url`, `topics`, `visibility`) |
| Create | `gh repo create {owner}/{name} --template u-ways/fastapi-app-template --public\|--private --description <text>` (no clone) |
| Read a file | `gh api repos/{owner}/{name}/contents/{path}?ref={branch}` (base64 content) |
| Head commit and its date | `gh api repos/{owner}/{name}/commits/{branch}` (`sha`, `commit.author.date`) |
| Bootstrap runs | `gh api "repos/{owner}/{name}/actions/workflows/BOOTSTRAP.yml/runs?per_page=5"` |
| Branch rules | `gh api repos/{owner}/{name}/rules/branches/{branch}` (a `pull_request` rule selects the pull-request path) |
| Ownership commit | `gh api graphql --input -` with `createCommitOnBranch`: both files in one commit, `expectedHeadOid`, message `chore(ownership): assign {name} to team {team}` |
| Ownership pull request | `gh pr list --head osp/ownership-{team} --json number,url,headRefOid,isCrossRepository,headRepositoryOwner` (gh matches the branch name only, so forks match too), `gh api -X POST repos/{owner}/{name}/git/refs --input -` (branch `osp/ownership-{team}` at the head), the commit above on that branch, `gh pr create --head osp/ownership-{team} --title <commit message> --body-file -`, `gh pr checks <n> --required --json name,bucket,link`, `gh pr view <n> --json files`, `gh pr merge <n> --squash --admin --match-head-commit <sha>` |
| Topics | `gh api -X PUT repos/{owner}/{name}/topics --input -` with the full `names` list |
| CI runs and jobs | `gh api "repos/{owner}/{name}/actions/workflows/CI.yml/runs?head_sha={sha}&per_page=20"`, `gh api repos/{owner}/{name}/actions/runs/{id}/jobs` |
| CI dispatch (fallback) | `gh workflow run CI.yml --repo {owner}/{name} --ref {branch}` |
| App repositories | `gh repo list {owner} --topic oss-platform-app --json name,url,visibility,repositoryTopics --limit 1000` |

Request bodies go through stdin (`--input -`, `--body-file -`), never argv. A 404 on `repos/{owner}/{name}` means
absent only while `gh repo create` has not reported that the name exists; if it has and the repository still reads
as 404, the token cannot see it and the run stops once with a token-scope hint instead of looping.
`createCommitOnBranch` was chosen over the contents API (one commit per file) and over a local clone (needs the
user's signing set-up and a working tree); GitHub signs commits made through it, which satisfies a signed-commit
rule (spike 1.4 confirms `verified: true`).

### D5. Teams come from the platform checkout, under the team-tenancy contract

`osp` reads `teams/*.yaml` from the local checkout: `--platform-dir`, `OSP_PLATFORM_DIR`, then the nearest ancestor
of the working directory containing `teams/` and `cli/pyproject.toml`. The cluster reads the snapshot that
`just apply-teams` publishes, so a local edit that has not been applied shows up as a missing namespace or project;
the doctor and the team-project step say so and name `just apply-teams`.

`osp.teams.parse_team` reads only the flat fields it needs and ignores the rest (full validation belongs to
`just validate-teams`):

| osp value | Source in `teams/<name>.yaml` | Rule |
|---|---|---|
| name | `name`, equal to the file stem | 2 to 24 characters, the team-tenancy name rule |
| display name | `displayName` | required |
| code owners | `codeowners` | bare handles; `osp` writes `@<handle>` in file order |
| description | `description` | optional |
| members | `members` | optional; read only by `osp doctor`, to explain why a listed member has no access yet |

Derived names, one function each in `osp.teams` and nowhere else: namespace `team-<name>`, project `<name>`, project
type `team-project`, pipeline `default`, portal owner `group:default/team-<name>` (on the Component), catalogue
owner `group:default/<name>` (in `catalog-info.yaml`, the template's form, which `osp validate` maps back to
`teams/<name>.yaml`), topic `team-<name>`. Spike 1.3 re-checks these
against the archived `team-tenancy` spec and copies the seeded files as fixtures.

### D6. Each app is a Component in its team's project

An app is a repository plus a Component of the same name and a Workload `<name>-workload`, in the team project
`<team>` of namespace `team-<team>`. `osp` reads but never creates, changes or deletes Projects.

- **Why:** team-tenancy creates that project, documents it as the place apps register, and gives it the team
  quota, network isolation and per-environment bindings. Team members hold the `developer` role there, which
  allows every call `osp app create` makes (D14), so developers run `osp` as themselves.
- **One Project per app** lost: the `developer` role cannot create Projects, so every `app create` would need a
  platform-engineer login; per-app Projects would also need the `team-project` type (immutable, enforced by
  admission) and would rely on the team controller to add bindings. Its benefit, one portal System per app, is
  small next to that.

Ownership is recorded with well-known keys only, on the Component (the portal resolves the Component annotation
before the Project's, per the OpenChoreo v1.3 "Backstage Entity Ownership" docs): `backstage.io/owner`,
`github.com/project-slug` and the label `app.kubernetes.io/managed-by: osp`. `osp` updates or deletes a Component
or Workload only when it carries that label; a same-named resource without it is a blocking error that names it.

Manifests for `osp app create orders-api --team payments` (JSON bodies of the same shape):

```yaml
# POST /api/v1/namespaces/team-payments/components (PUT .../components/orders-api to update)
apiVersion: openchoreo.dev/v1alpha1
kind: Component
metadata:
  name: orders-api
  namespace: team-payments
  labels: {app.kubernetes.io/managed-by: osp}
  annotations:
    openchoreo.dev/display-name: orders-api
    openchoreo.dev/description: <description>
    backstage.io/owner: group:default/team-payments
    github.com/project-slug: u-ways/orders-api
spec:
  owner: {projectName: payments}
  componentType: {kind: ClusterComponentType, name: deployment/rollout-service}
  autoDeploy: true
  # no parameters: rollout-service takes the port from the Workload's http endpoint; for a type whose schema
  # declares `port` (upstream deployment/service), osp adds parameters: {port: <the http endpoint's port>}
---
# POST /api/v1/namespaces/team-payments/workloads (PUT .../workloads/orders-api-workload to update)
apiVersion: openchoreo.dev/v1alpha1
kind: Workload
metadata:
  name: orders-api-workload
  namespace: team-payments
  labels: {app.kubernetes.io/managed-by: osp}
spec:
  owner: {projectName: payments, componentName: orders-api}
  container:
    image: ghcr.io/u-ways/orders-api:<40-hex sha>
    env:                             # workload.yaml first, then identity settings it does not set (D7)
      - {key: FAULT_EVERY, value: "0"}
      - {key: METRICS_ENABLED, value: "true"}
      - {key: OIDC_ISSUER, value: http://thunder.openchoreo.localhost:8180}
      - {key: OIDC_AUDIENCE, value: orders-api}
      - {key: OIDC_JWKS_URL, value: http://thunder.openchoreo.localhost:8180/oauth2/jwks}
  endpoints:
    http: {type: HTTP, port: 8080, visibility: [external], displayName: HTTP API}
  source:                            # provenance for delivery insights
    commit: <40-hex sha>
    branch: main
    repository: https://github.com/u-ways/orders-api
    authoredAt: <the commit's author date>
```

`commit-sha` contract: `osp` writes no `commit-sha` annotation. The golden-path type derives it from the
`:<40-hex>` image tag, which the template guarantees and the coverage guardrail keys on. Updates read the object,
change only the fields above and `PUT` it back, so fields set by the platform or the portal survive.

App names are 3 to 40 characters: the longest derived names are `<name>-workload` (49) and the binding
`<name>-production` (51), leaving room under the 63-character limit for labels and DNS names that OpenChoreo
derives with suffixes. Reserved names (exit 2): every team name in the checkout, and the repositories
`oss-platform`, `fastapi-app-template` and `oss-security-workflows`.

### D7. Workload from the repository's `workload.yaml`, plus identity settings and provenance

`osp` reads OpenChoreo's workload descriptor (`workload.yaml` at the repository root) through the contents API and
converts it: the `endpoints` list becomes the `endpoints` map keyed by name (`type`, `port`, `targetPort`,
`visibility`, `basePath`, `displayName`; `schemaFile` is ignored), `configurations.env` becomes `container.env`
(`name` to `key`, `value` or `valueFrom.secretKeyRef`). `configurations.files` and `dependencies` are not supported
yet and produce a warning. Without a descriptor `osp` uses one HTTP endpoint `http` on port 8080 with `external`
visibility. When the component type's parameter schema declares `port` (read from the ClusterComponentType, which
team members may read), the Component's `port` parameter is the port of the endpoint named `http` (or the only
endpoint); `deployment/rollout-service` declares none and reads the endpoint itself.

Identity settings: the template's service refuses to start without `OIDC_ISSUER`, and no platform change supplies
it today. `osp` therefore appends `OIDC_ISSUER` (`OSP_APP_OIDC_ISSUER`, default the ThunderID issuer on the
registry's port), `OIDC_AUDIENCE` (the app name) and `OIDC_JWKS_URL` (`OSP_APP_OIDC_JWKS_URL`, default
`<issuer>/oauth2/jwks`, reachable from pods through the hairpin) whenever `workload.yaml` does not set them. This is
a contract item: once the golden-path type or `platform-core` supplies them per environment, `osp` drops its
defaults (open question below).

- **`occ workload create --descriptor`** lost as the primary path: it needs a local copy of the repository and
  shell-outs that are harder to test; the conversion is about 40 lines.

### D8. Check-then-act steps, no state machine

A command builds an ordered list of steps. Each step has `observe()` (read-only, returns facts and whether the step
is converged), `describe()` (the plan row) and `apply()`; waits are steps that poll `observe()` until converged or
timed out; checks have no `apply()` and turn a failed observation into a blocking error. Execution is a loop:
observe; if converged report `unchanged`; else apply and observe again. Facts observed by earlier steps (default
branch, head commit, current namespace) feed later ones. A dry run calls only `observe()` and `describe()`; when an
earlier step would create something, later steps describe their predicted action without reading. There is no
stored progress: re-running observes again, which is what makes resume work.

`osp app create` steps:

| # | Step | Converged when | Action (marker) |
|---|---|---|---|
| 0 | preflight (check) | inputs valid; GitHub token is the owner's; API verified (D3); token valid; every action of D14 allowed in `team-<team>`/`<team>` | none: blocking errors, before any change |
| 1 | repository | `<owner>/<name>` exists and was generated from the template | create from template (`+`) |
| 2 | bootstrap (wait) | `.github/workflows/BOOTSTRAP.yml` absent on the default branch and `catalog-info.yaml` `metadata.name` equals the app; a failed or cancelled bootstrap run stops at once with its URL | poll every 5 s, default timeout 300 s |
| 3 | claim (topics) | `oss-platform-app` and `team-<team>` present; another `team-*` topic is a blocking error pointing to `osp app owner set` | replace the topic list (`+` new repository, `!` otherwise) |
| 4 | ownership | `spec.owner`, the slug annotation and the first `*` rule match the team | one commit, direct or through a pull request (D11) |
| 5 | team project (check) | namespace `team-<team>`, Project `<team>` of type `team-project`, and its `development` ProjectReleaseBinding exist | waits up to 60 s for the binding, then a blocking error naming `just apply-teams` and `just show-team-status` |
| 6 | component | osp-managed Component with the D6 fields | create (`+`) or update (`!`); unmanaged same name: blocking error |
| 7 | image (wait) | the `CI.yml` run for the head commit concluded `success` and its `Publish` job concluded `success` | poll every 15 s, default timeout 1200 s; a failed run, or a successful run with `Publish` skipped, stops with its URL |
| 8 | package (check) | anonymous token and manifest `HEAD` for `ghcr.io/<owner>/<name>:<sha>` answer 200 | blocking error with the package settings URL (dry run: a `!` "manual: make the package public" row) |
| 9 | workload | osp-managed Workload with the image of that commit, the converted endpoints and env, and the source | create (`+`) or update (`!`) |
| 10 | development (wait) | `<name>-development` is `Ready` and its `releaseName` is a ComponentRelease whose `workload.container.image` is the expected image | poll every 5 s, default timeout 600 s; on timeout print diagnostics |

- The claim comes before the ownership commit so a resume sees whose repository it is: a repository is claimed by
  a team only through its `team-<team>` topic, never through `catalog-info.yaml`, because the template's default
  owner `group:default/platform` is a real team.
- The head commit is read after step 4, so the image of the ownership commit is the one deployed. If no CI run for
  the head appears within 120 seconds, `osp` dispatches `CI.yml` on the default branch once.
- `OSP_PULL_CHECK=warn` turns step 8 into a `!` warning row for runs that place the image in the cluster by other
  means (the capstone's relay import); the default is `fail`.
- Development diagnostics on timeout: the binding's last condition message, then the binding's resource tree
  (`k8sresources/tree`) and the Warning events of its Pods and Deployment (`k8sresources/events`), printed as
  `reason: message` (for example `CrashLoopBackOff`, `ImagePullBackOff`, `FailedCreate` with an admission denial).
- Re-running after a new commit on the default branch: steps 1 to 6 report `unchanged`, step 7 waits for the new
  head's image, step 9 updates the Workload (`!`), and autoDeploy moves `development` to the new release, which step
  10 confirms. Spike 1.2 showed that autoDeploy moves the existing binding; the fallback stays as a safety net:
  when the binding is still on another image after 60 seconds, step 10 points `<name>-development` at the
  Component's latest release of the expected image (`releasebinding:update` is in the developer role).
- A Ready condition can outlive the spec it was computed for: right after autoDeploy moves `releaseName`, the
  binding may still report the previous release's `Ready=True`. Before a run changes the Workload (or the binding)
  so that the binding moves to another image, step 9 records the generation the binding's controller has observed
  (`observedGeneration` of the Ready condition, else of the status; the API omits `metadata.generation`), and step
  10 counts Ready only once it reports a newer one.

`--timeout SECONDS` overrides the limit of every wait in the run.

`osp app owner set <app> --team <new>` steps (every transfer is a move, because every team has its own namespace):

| # | Step | Converged when | Action (marker) |
|---|---|---|---|
| 0 | preflight (check) | as above; the current registration is found (the osp-managed Component `<app>` in a team namespace other than `team-<new>`); it has no release binding outside `development`; D14 actions allowed in both namespaces | blocking errors, before any change |
| 1 | claim (topics) | `team-<new>` replaces the old team topic | replace (`!`) |
| 2 | ownership | records match `<new>` | one commit, direct or through a pull request (`!`) |
| 3 | team project (check) | as step 5 above, for `<new>` | blocking error |
| 4 | component | osp-managed Component in `team-<new>`, project `<new>` | create (`+`) |
| 5 | workload | osp-managed Workload in `team-<new>` with the old Workload's image, endpoints, env and source | create (`+`) |
| 6 | development (wait) | the new `<app>-development` is Ready on that image | poll, timeout as above |
| 7 | old workload | absent from the old namespace | delete (`-`) |
| 8 | old component | absent from the old namespace | delete (`-`) |

The old registration is deleted only after the new binding is Ready. Deleting the Workload explicitly before the
Component keeps the move inside the developer role even if the Component deletion does not cascade to it; spike 1.2
confirmed that the controller removes the old bindings and releases with the Component, so the developer role's
lack of `releasebinding:delete` does not matter. Promoted apps are refused: moving them would drop their staging
and production deployments, which needs a platform migration (documented in `docs/osp-cli.md`).

- **A records-only transfer** (change the repository records and owner annotation, leave the app in the old
  namespace) lost: the portal would show an owner whose members cannot reach the app, because access follows the
  namespace.
- **An in-place transfer between teams that share a namespace** dropped: under the team-tenancy contract no two
  teams share one.

Concurrent runs for the same app are tolerated rather than locked: `gh repo create` reporting that the name exists,
an API `409` and a stale `expectedHeadOid` all lead to observing again.

### D9. Output, logging and exit codes

- `cli/src/osp/output.py` renders tables as fixed-width columns (no table library), JSON with `json.dumps(...,
  indent=2, sort_keys=True)`, and plans:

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

  ```text
  Plan for orders-api (team payments -> catalogue):
  ! set     topics      u-ways/orders-api                    team-payments -> team-catalogue
  ! commit  ownership   u-ways/orders-api                    owner group:default/catalogue
  + create  component   team-catalogue/orders-api            deployment/rollout-service, project catalogue
  + create  workload    team-catalogue/orders-api-workload   ghcr.io/u-ways/orders-api:<sha now running>
  - delete  workload    team-payments/orders-api-workload
  - delete  component   team-payments/orders-api
  Plan: 2 to create, 2 to change, 2 to delete. Waits: development.
  ```

  In a terminal `+` is green, `!` amber and `-` red; `NO_COLOR` and pipes get plain text. After a real run the table
  lists `STEP  TARGET  RESULT` (`created`, `updated`, `unchanged`, `deleted`, `waited 2m14s`) followed by the
  repository, CI and portal links and, for a new repository, a `next:` line about `just configure-repository`.
- JSON documents (one per command, keys always present):

  | Command | Document |
  |---|---|
  | `team list` | `[{"name","displayName","namespace","project","codeowners"}]` |
  | `app list` | `[{"app","team","namespace","project","componentType","repository","registered","environments"}]`; `registered` is `true`, `false` or `null` |
  | `app create`, `app owner set` | `{"app","team","namespace","project","dryRun","steps":[{"marker","action","kind","target","detail","result"}],"links":{}}` |
  | `validate` | `{"diagnostics":[{"severity","file","line","message"}],"teams","apps","errors","warnings"}` |
  | `doctor` | `{"checks":[{"name","status","detail","hint"}],"ok"}` |

  `add-capstone-demo` reads `project`, `team`, `registered` and `environments` from `app list` and `ok` from
  `doctor`.
- `cli/src/osp/logs.py` configures the standard `logging` module once per run: a JSON formatter
  (`{"time","level","event","run_id","message",...fields}`) or a pretty formatter (`warning: message (k=v)`), chosen
  by `OSP_LOG_FORMAT`, else by `stderr.isatty()`. Events are named `<command>.<step>.<outcome>`, for example
  `app.create.repository.created`. `run_id` is `uuid4().hex`.
- `cli/src/osp/errors.py` defines `UsageError` (exit 2) and `OspError` (exit 1, with `step` and an optional `hint`).
  `main()` logs the failure as one record (`level: error`, `event: osp.failed`, `step`, `hint`) as the last thing
  written to stderr. The pretty formatter renders that record as `error: <message> (step=<step>)` and
  `hint: <hint>`; the JSON formatter as one object. An unexpected exception becomes the same record with exit 1
  (the traceback only at `-vv`). argparse usage errors are plain text, because they happen before logging starts.

### D10. Dependencies, layout and tooling

| Item | Version | Where pinned |
|---|---|---|
| Python | 3.14 (`requires-python = ">=3.14"`, `.python-version` `3.14`) | `cli/pyproject.toml`, `cli/.python-version` |
| httpx | 0.29.0 | `cli/pyproject.toml` (exact), `cli/uv.lock` |
| ruamel.yaml | 0.19.1 (round-trip edits that keep comments and key order) | `cli/pyproject.toml` (exact), `cli/uv.lock` |
| ruff | 0.17.6 | `cli/pyproject.toml` dev group (exact), `cli/uv.lock` |
| mypy | 2.4.1 | same |
| pytest | 9.2.0 | same |
| pytest-cov | 7.1.0 | same |
| build backend | `uv_build>=0.12.6,<0.14` | `cli/pyproject.toml` |
| uv | 0.13.10, `[tool.uv] required-version = "==0.13.10"` | `UV_VERSION` already in `versions.env` (bootstrap); recipes resolve it first on `PATH` |
| gh | 2.40.0 or later (multi-account `auth token --user`) | checked by `osp doctor` |
| occ | `OPENCHOREO_VERSION` (1.3.3) and the occ checksum key the foundation already defines | `versions.env`; no new keys |
| OpenChoreo API | v1 paths of control plane 1.3.x | `osp doctor` warns on another minor |

Runtime pins are exact in `pyproject.toml` because `uv tool install` resolves from the project metadata, not from
`uv.lock`; `just install-osp` therefore passes the lockfile's versions as constraints, and the guide says that a
remote install from git resolves the transitive dependencies fresh (use a tag or full SHA, or a checkout). `cli/pyproject.toml` and `cli/uv.lock` are therefore named in the `versions.env` header (bootstrap's
`repository-workflow` exception for every uv project), Dependabot's `uv` ecosystem keeps both current through a `/cli` entry, and a
packaging test asserts that the two agree. A direct `uv tool install` from git builds through the `uv_build` backend,
so a workstation uv of 0.12.6 or later works; `required-version` only governs project commands, which run through
the recipes. The dev group pins the same ruff and mypy versions that `add-team-tenancy` already put in the
repository's shared `tools/` project (which `add-capstone-demo` also uses); a bump changes both together. Data models are frozen `dataclasses`; naming rules are linear character scans, not regular expressions on
untrusted input. `pydantic` was rejected as a heavy dependency for a dozen fields. `uv` 0.13 prefers Python 3.15
when none is pinned, so every recipe passes `--python 3.14`.

```text
cli/
  pyproject.toml            # project osp-cli 0.1.0, script osp = "osp.__main__:main", ruff/mypy/pytest/coverage config
  uv.lock
  .python-version           # 3.14
  src/osp/
    __init__.py             # __version__ and install provenance from importlib.metadata (direct_url.json)
    __main__.py             # main(argv=None, deps=None) -> int; exception to exit-code mapping
    cli.py                  # parser tree and handler dispatch
    deps.py                 # Deps: settings, github, ghcr, openchoreo, clock, stdout/stderr, tty flags (injected in tests)
    settings.py             # every default and contract constant (see table below)
    errors.py  logs.py  output.py  naming.py   (logs.py, not logging.py, so the standard module is never shadowed)
    teams.py                # discovery of the checkout, parse_team(), derived names, port registry read
    descriptors.py          # catalog-info edit, CODEOWNERS rebuild, workload.yaml conversion
    github.py               # GitHub protocol + GhCli adapter (subprocess runner injected)
    ghcr.py                 # anonymous pull check (httpx)
    openchoreo.py           # OpenChoreo protocol + HttpOpenChoreo adapter + API verification + token sources + authz
    steps.py                # Step protocol, plan and execution loop, wait helper
    commands/{team_list,app_create,app_list,app_owner_set,validate,doctor}.py
  tests/
    fakes.py                # FakeGitHub, FakeGhcr, FakeOpenChoreo, FakeClock, FakeRunner
    fixtures/               # platform/teams/*.yaml, platform/ports.tsv, app-repo/*, openchoreo/*.json, github/*.json
    test_<module>.py and test_cmd_<command>.py (one test per spec scenario, named after it)
```

Settings (`cli/src/osp/settings.py`), each overridable by its environment variable:

| Setting | Variable | Default |
|---|---|---|
| GitHub owner | `OSP_GITHUB_OWNER` | `u-ways` |
| Template | `OSP_TEMPLATE_REPO` | `u-ways/fastapi-app-template` |
| Platform checkout | `OSP_PLATFORM_DIR` | discovered (D5) |
| API URL | `OSP_OPENCHOREO_URL` | occ context, else `http://api.openchoreo.localhost:<registry port>` (D3) |
| API token | `OSP_OPENCHOREO_TOKEN` | occ credential (D3) |
| Portal URL | `OSP_PORTAL_URL` | `http://openchoreo.localhost:<registry port>` |
| Component type | `OSP_COMPONENT_TYPE` | `deployment/rollout-service` |
| Pull check | `OSP_PULL_CHECK` | `fail` (`warn` for relay imports) |
| App identity issuer | `OSP_APP_OIDC_ISSUER` | `http://thunder.openchoreo.localhost:<registry port>` |
| App JWKS URL | `OSP_APP_OIDC_JWKS_URL` | `<issuer>/oauth2/jwks` |
| Server ssh host | `OSS_PLATFORM_SERVER` (shared with bootstrap) | `u-server` |
| Reserved workstation ports | `OSS_WORKSTATION_RESERVED_PORTS` (shared with the foundation) | the foundation's list; a test compares the copy with the foundation's tunnel script |
| Log format | `OSP_LOG_FORMAT` | detected |
| Contract constants | none | `BOOTSTRAP_WORKFLOW=.github/workflows/BOOTSTRAP.yml`, `IMAGE_WORKFLOW=.github/workflows/CI.yml`, `PUBLISH_JOB=Publish`, `IMAGE_REF=ghcr.io/{owner}/{name}:{sha}`, `DEFAULT_PORT=8080`, `DEVELOPMENT_ENVIRONMENT=development`, `APP_TOPIC=oss-platform-app`, `TUNNEL_RECIPE=just open-tunnels openchoreo`, `LOGIN_RECIPE=just login-occ`, `TEAMS_APPLY_RECIPE=just apply-teams`, `REGISTRY_ROW=openchoreo`, `RESERVED_REPOSITORIES` |

There is no configuration file: flags, then environment variables, then defaults. The expected occ version is read
from `OPENCHOREO_VERSION` in the checkout's `versions.env` (1.3.3 when no checkout is found).

### D11. Ownership records in the repository

- `catalog-info.yaml` is edited with ruamel.yaml round-trip mode: only `spec.owner` and
  `metadata.annotations["github.com/project-slug"]` change. If `metadata.name` names another app the step fails
  instead of adopting the repository.
- `.github/CODEOWNERS` is rebuilt line by line: blank lines, comments and other rules are kept verbatim, including
  indentation, separators, trailing comments and the file's newline style. When the first rule's pattern is `*`, its
  owners become the team's (de-duplicated case-insensitively, first spelling kept). When no `*` rule exists,
  `* <owners>` is inserted after the leading block of comments and blank lines and before the first rule, because
  GitHub applies the last matching pattern: a trailing `*` would override every path rule. A `*` rule that is not
  the first rule, or a second `*` rule, is an error the step will not repair, since moving it changes which owners
  apply; `osp validate` reports the same as `ERROR`. The file is converged when the output equals the input.
- Topics: `oss-platform-app` and `team-<name>`; other `team-*` topics are removed by `owner set` (and refused by
  `app create`), everything else is kept.
- Commit path: when `rules/branches/{default}` contains a `pull_request` rule (the template's `Managed: Default
  Branch` after `just configure-repository`), the ownership commit goes to `osp/ownership-<team>` (created at the
  head, or reused if it exists), a pull request titled with the commit message is opened (or reused), `osp` waits
  for its required checks (poll 15 s, the image timeout or `--timeout`), stops with the pull request URL if one
  fails, and merges with `gh pr merge --squash --admin` (the owner's bypass works only through a pull request).
  Otherwise the commit goes straight to the default branch.
- The admin merge bypasses the review rule, so it is fenced. App repositories are public and the branch name is
  predictable, and `gh pr list --head` matches a fork's branch of the same name, so `osp` stops when any open pull
  request from another repository uses that name, and only uses its own. The records it commits to the branch
  are the ones computed from the default branch's head, whatever the branch held before. It merges only when the
  pull request changes nothing but those records (`gh pr view --json files`) and with `--match-head-commit` set to
  the commit it checked, so a push after the checks makes GitHub refuse the merge. When the branch has a
  `required_status_checks` rule, a pull request on which no required check has reported is still waiting, never
  passed, and the wait ends in an error rather than a merge.
- Rulesets: `osp app create` does not apply the template's rulesets. It ends with a `next:` line telling the owner
  to clone the repository and run `just configure-repository` (the template's documented step), and every later
  ownership change takes the pull-request path automatically.

### D12. Distribution, version and recipes

- Remote install: `uv tool install --python 3.14 "git+https://github.com/u-ways/oss-platform@<tag-or-sha>#subdirectory=cli"`.
  The tool is named `osp-cli`; its executable is `osp`. No binaries, no PyPI.
- Version: the package version stays `0.1.0` and changes only when the CLI's interface changes (a `feat(osp)` or
  breaking commit). Installs are told apart by provenance: `osp --version` prints
  `osp 0.1.0 (git <requested ref> <12-hex commit>)` from PEP 610 `direct_url.json`, `osp 0.1.0 (editable)` for a
  checkout, `osp 0.1.0 (unknown)` otherwise. Deriving the version from the repository's release tags was rejected:
  `uv_build` has no dynamic versions, and the platform's releases are not CLI releases.
- Recipes live in `just/osp-cli.just`, imported by the root `justfile`, in `[group('cli')]`, each with a one-line
  comment and `[working-directory: 'cli']` where they run uv:

  | Recipe | Runs |
  |---|---|
  | `format-cli` | `uv run --locked ruff format . && uv run --locked ruff check --fix .` |
  | `lint-cli` | `uv run --locked ruff format --check .` then `uv run --locked ruff check .` |
  | `typecheck-cli` | `uv run --locked mypy` |
  | `test-cli *ARGS` | `uv run --locked pytest {{ARGS}}` (coverage floor 90%, branch coverage) |
  | `check-cli` | `lint-cli typecheck-cli test-cli`; `check` depends on it |
  | `install-osp` | `uv export --project cli --locked --no-dev --no-emit-project` into a temporary constraints file, then `uv tool install --force --python 3.14 --editable ./cli --constraints <file>` (repository root), so the installed tool has exactly the locked versions |
  | `run-osp *ARGS` | `uv run --project cli --locked --python 3.14 osp {{ARGS}}` (repository root, so relative paths behave as typed) |
  | `install-desk-tools` | `scripts/install-tools.sh --link-user-bin desk`: the pinned, checksum-verified tools of the workstation group `TOOLS_DESK="occ"`, linked into `~/.local/bin` like `just login-occ` does, so an installed `osp` finds `occ` outside the recipes |

- There is no `validate-teams` recipe here: `team-tenancy` owns that name and full team-file validation. Instead, a
  test in `test-cli` runs `osp validate` against the repository's own `teams/`, so a team file `osp` cannot read
  fails `just check`.
- CI needs no change: it already runs `just install-tools` (uv is in `TOOLS_CHECK`) and `just check`. `uv run
  --locked` fails on a stale `cli/uv.lock`.

### D13. Doctor checks

Run in this order, read-only, results collected rather than stopping at the first failure. Each check has a
5-second budget except ssh (10 seconds, because the connect timeout is followed by authentication).

| Check | ok when | fail or warn, hint |
|---|---|---|
| gh | `gh --version` is 2.40.0 or later | fail: install gh |
| GitHub login | a token resolves and `gh api user` returns the owner | fail: `gh auth login`, or unset `GH_TOKEN` |
| template | `gh api repos/u-ways/fastapi-app-template` reports `is_template: true` | fail |
| platform checkout | discovered and every team file parses | fail: `--platform-dir` or `OSP_PLATFORM_DIR` |
| occ | `occ version` reports `OPENCHOREO_VERSION` | warn on another version; fail when missing and `OSP_OPENCHOREO_TOKEN` is unset: `just install-desk-tools` |
| server | `ssh -o BatchMode=yes -o ConnectTimeout=5 "$OSS_PLATFORM_SERVER" true` succeeds | warn: check the tailnet and ssh config |
| API URL | its port is not a reserved workstation port | fail: names the port and the registry's port |
| tunnel | a TCP connection to the API host and port succeeds, trying every resolved address in order (`socket.create_connection` semantics); the detail names the address that connected | fail: `just open-tunnels openchoreo` |
| API identity | the protected-resource metadata has the OpenChoreo shape (D3) | fail: something else answers on this port |
| API | `/health` and `/ready` return 200 | fail: show status |
| API version | `/version` is 1.3.x | warn |
| authentication | a token resolves, is not expired and `GET /api/v1/namespaces?limit=1` returns 200 | fail: `just login-occ`; the row shows the subject and expiry, never the token |
| team `<name>` | namespace `team-<name>` and project `<name>` exist; `authz/evaluates` gives the access level `write` (`component:create`), `read` (`component:view`) or `none` | warn per missing namespace (`just apply-teams`); warn when the signed-in subject is listed in the team's `members` but has access `none` (`just apply-teams`, `just show-team-status`, then `just login-occ`); warn when no team is `write` |

### D14. Permission preflight

`osp` sends one `POST /api/v1/authz/evaluates` per run with one request per action and scope, without
`subject_context` so the caller is evaluated; resource `{type: <kind>, hierarchy: {namespace, project}}`:

| Command | Scope | Actions |
|---|---|---|
| `app create` | `team-<team>` / `<team>` | `project:view`, `projectreleasebinding:view`, `component:view`, `component:create`, `component:update`, `workload:view`, `workload:create`, `workload:update`, `releasebinding:view`, `componentrelease:view` |
| `app owner set` | `team-<new>` / `<new>` | `project:view`, `projectreleasebinding:view`, `component:create`, `workload:create`, `releasebinding:view`, `componentrelease:view` |
| `app owner set` | `team-<old>` / `<old>` | `component:view`, `component:delete`, `workload:view`, `workload:delete`, `releasebinding:view` |
| `app list`, `doctor` | each team | `component:view` (and `component:create` for the doctor's access level) |

A denied action is a blocking error naming the action and the namespace, with the hint that the identity needs
membership of the group `team-<team>` (or a platform-engineer login for transfers between teams the caller is not in
both of). A `403` from any later call maps the method and path to its action (`PUT .../workloads/...` is
`workload:update`) for the same hint, which names the denied actions and the namespace. When every action in a
scope is denied, the usual cause is a team that is not published yet (its access binding and group exist only once
`just apply-teams` has run, and the evaluate endpoint denies everything before that), so the hint also names
`just apply-teams`, `just show-team-status` and a fresh `just login-occ`. When security is disabled the preflight is
skipped. Spike 1.2 found the evaluate endpoint open to developers, so the planned fallback (reading the target
namespace's Components) was not built.

### D15. Testing

- Scenario tests call `main(argv, deps)` with fakes and assert stdout, stderr and the exit code; each is named
  after its spec scenario (`test_unknown_team`, `test_second_run_changes_nothing`, ...).
- `FakeGitHub` keeps repositories, files, topics, branch rules, pull requests, workflow runs and jobs in memory,
  can script the bootstrap commit to land after N polls or the bootstrap run to fail, and records every mutation;
  `FakeGhcr` answers the token and manifest calls per package visibility; `FakeOpenChoreo` keeps resources per
  namespace and kind, evaluates permissions from a role table, mimics autoDeploy (a new ComponentRelease per
  Workload change) and can script binding readiness and pod events; `FakeClock.sleep()` advances time instantly, so
  timeouts are tested without waiting.
- Adapter tests: `GhCli` against a `FakeRunner` that checks argv and environment (no token in argv) and returns
  recorded JSON; `HttpOpenChoreo` and the GHCR check against `httpx.MockTransport` with the fixtures recorded in
  spikes 1.2 and 1.4; token sources against a temporary `HOME` holding `.openchoreo/config`.
- A shared contract suite runs against both the fakes and the adapters with recorded fixtures, so the fakes cannot
  drift from the real responses.
- A packaging test asserts the exact runtime pins in `pyproject.toml` equal the versions in `uv.lock`.
- An autouse fixture blocks sockets, so the suite cannot reach the network.
- Live verification (task group 13) runs on the workstation against the real platform and a dedicated smoke app;
  it is not part of `just check`. The parts that need the app moved to `add-capstone-demo` (tasks 1.12 to 1.15).

## Spike results (2026-12-02)

Recorded on the platform (OpenChoreo v1.3.3, ThunderID chart 1.0.1) through the tunnel, as the seeded
`payments-dev@example.org` (groups `[team-payments]`, signed in with the `openchoreo-cli` PKCE flow). Redacted replies
are in `cli/tests/fixtures/openchoreo/` and `cli/tests/fixtures/github/`; the spike objects were deleted afterwards.

| Spike | Finding | Effect |
| --- | --- | --- |
| 1.1 Template | The merged template specs match D10's constants: `BOOTSTRAP.yml` commits `chore: bootstrap from fastapi-app-template` and dispatches `CI.yml`; `Publish` runs on `main` after `Validate`, `Build` and `Security`; images are `ghcr.io/<owner>/<repo>:<40-hex sha>`; port 8080; `workload.yaml` has one `http` endpoint and already sets `OIDC_AUDIENCE` to the app name (platform-integration "Identity settings contract"), so for template apps `osp` adds only `OIDC_ISSUER` and `OIDC_JWKS_URL`; `catalog-info.yaml` starts with `group:default/platform`; `CODEOWNERS` starts with `* @u-ways`. The template's own `main` carries a `pull_request` rule (`rules/branches/main`), as generated repositories will after `configure-repository` | No change |
| 1.2 Metadata | `/.well-known/oauth-protected-resource` answers without credentials with `resource: http://api.openchoreo.localhost:8180/mcp`, `authorization_servers`, `openchoreo_security_enabled: true` and the `openchoreo-cli` client | Origins are compared, not full URLs (D3) |
| 1.2 Authorisation | `POST /api/v1/authz/evaluates` without `subject_context` works for a developer; resource types are the action prefixes (`component`, `workload`, `project`, ...); `component:create` allowed in `team-payments`, denied in `team-catalogue` ("no matching policies found"); `releasebinding:delete` denied | No fallback needed (D14) |
| 1.2 Lists | A list in a namespace the caller may not read answers 200 with no items, not 403; `GET /api/v1/namespaces` lists only `team-payments`; reading one object there answers 403 `FORBIDDEN` | `osp app list` decides readability through `authz/evaluates`, never from a 403 |
| 1.2 Registration | REST create, `PUT` (annotations kept) and delete of a Component of `deployment/rollout-service` without `parameters` and of its Workload succeed as the developer; the API adds the labels `openchoreo.dev/project` and `openchoreo.dev/component`; the `rollout-service` schema has no `port` (its pre-render rules require exactly one HTTP endpoint with `port` equal to `targetPort`) | No fallback; the D6 manifests are what the fixtures record |
| 1.2 autoDeploy | A Workload creates `osp-spike-development` at once; changing the Workload image creates a new ComponentRelease and moves the existing development binding to it (Ready again in about 30 s) | The D8 fallback stays as a safety net only |
| 1.2 Rendering | The rendered Deployment carries `commit-sha` equal to the 40-hex image tag; the template image starts with the D7 `OIDC_*` values and answers `/health` 200 through the `apps` forward; a token with another audience gets 401 `Invalid token` (not 503), so the JWKS is reachable from the team cell | No change |
| 1.2 Diagnostics | Without `OIDC_ISSUER` the pod crash-loops: the binding stays `ResourcesProgressing`, `k8sresources/tree` shows the Pod's container `waiting.reason: CrashLoopBackOff`, and `k8sresources/events` (`kind`, `version`, `name`, optional `group`) returns `BackOff` and probe `Unhealthy` Warnings | D8's timeout diagnostics read exactly these |
| 1.2 Deletion | Deleting the Workload, then the Component, removes the bindings and ComponentReleases with it | A transfer needs no `releasebinding:delete` |
| 1.2 Portal | The portal catalogue lists `component:team-payments/osp-spike` with owner `group:default/team-payments` and system `payments`, about 2 s after the Component was created | No change (the Group entity itself stays unresolved while `portal-groups` is SKIP) |
| 1.2 Login | `occ login` completes its PKCE flow through the tunnel (callback on `127.0.0.1`), and writes `~/.openchoreo/config`, which `osp` reads without changing it | No fallback |
| 1.3 Teams | The archived `team-tenancy` spec and `teams/README.md` match D5 (flat fields, `team-<name>`, project `<name>` of `team-project`, owner `group:default/team-<name>`, apps as Components in the team project, no role bindings or Projects created by tools) | Fixtures copied to `cli/tests/fixtures/platform/` |
| 1.4 GitHub | Not run: creating `u-ways/osp-smoke-api` was refused by the permission system of both implementing sessions, so the bootstrap, verified-commit, package-visibility and pull-request paths were not exercised on a live repository. GHCR behaves as the facts above say for the cases available: the anonymous token request answers 403 for the missing package and 200 (manifest `HEAD` 200) for the public template image | Moved to `add-capstone-demo` task 1.12 with the live runs of group 13 (its tasks 1.13 to 1.15); the fakes follow the template's specs |

## Contracts with other changes

| Contract | Owner | What `osp` relies on |
|---|---|---|
| Team files and derived names | `team-tenancy` | flat fields; `team-<name>`, project `<name>` of type `team-project` with bindings, pipeline `default`, portal owner `group:default/team-<name>`, `developer` role in the own namespace, `just apply-teams`, `just show-team-status` |
| Ports and tunnels | `platform-foundation` | registry row `openchoreo` (8180), `OSS_WORKSTATION_RESERVED_PORTS`, `just open-tunnels`, `OSS_PLATFORM_SERVER`, occ pinned through `OPENCHOREO_VERSION` and installed by `scripts/install-tools.sh` |
| API, issuer, login | `platform-core` | URLs on 8180, protected-resource metadata, ThunderID JWKS at `/oauth2/jwks`, `just login-occ`, `just open-portal` |
| Golden-path type | `progressive-delivery` | `deployment/rollout-service`, port from the Workload's single HTTP endpoint (no `port` parameter), and `commit-sha` from a 40-hex image tag |
| Template | `fastapi-app-template` | `BOOTSTRAP.yml`, `CI.yml` with `Publish`, image `ghcr.io/<owner>/<repo>:<sha>`, port 8080, `workload.yaml`, `catalog-info.yaml`, first `*` rule in `CODEOWNERS`, `just configure-repository` |
| Consumers | `add-capstone-demo` | the JSON documents of D9, re-runs that follow the default branch, `OSP_PULL_CHECK=warn` with the relay |

Differences raised with their owners rather than worked around silently: the template's identity settings need a
platform owner (D7).

## Risks / Trade-offs

- [The template's names (workflow files, `Publish`, bootstrap commit) change before it merges] → every name is one
  constant in `settings.py`, and spike 1.1 re-checks them against the merged template specs.
- [`team-tenancy` changes a derived name] → the names live in one module; spike 1.3 re-checks the archived spec and
  a test reads the repository's own `teams/`.
- [The evaluate endpoint is not open to developers, or uses other resource type names] → resolved by spike 1.2: it
  is open to developers and its resource types are the action prefixes (D14); no fallback was needed.
- [Deleting a Component does not remove its bindings, and the developer role cannot] → resolved by spike 1.2:
  deleting the Workload, then the Component, removes the bindings and ComponentReleases with it, so a transfer
  leaves nothing behind; `osp app list` lists Components, so an orphaned binding would not show anyway.
- [autoDeploy does not move an existing development binding to a new release] → resolved by spike 1.2: it moves
  it; the D8 fallback (update the binding's `releaseName`) stays as a safety net.
- [A Ready condition left from the previous release is read as the new one] → the development wait counts Ready
  only for a generation newer than the one the binding had before the run moved it (D8).
- [PKCE login cannot complete through the tunnel (issuer or callback mismatch)] → resolved by spike 1.2: `occ
  login` completes through the tunnel; `occ login --client-credentials` stays the automation path.
- [The REST API rejects a create or update that occ handles] → resolved by spike 1.2: the D6 manifests create,
  update and delete through REST, recorded as fixtures; `occ apply -f` was not needed.
- [The service crash-loops because identity settings are wrong] → `osp` supplies the three variables (D7) and the
  development wait prints the pod reason; spike 1.2 proved that the template pod starts with them.
- [New GHCR packages are private, so the first image cannot be pulled] → the package step stops before the
  Workload with the one-time remedy and the settings URL; re-running resumes. `osp` never changes package
  visibility (the web UI is the only way).
- [Ownership changes stop working once the owner applies the template's rulesets] → the pull-request path (D11),
  proven offline; its live proof on a real repository moved to `add-capstone-demo` (task 1.12).
- [An outsider's fork opens a pull request from `osp/ownership-<team>` and osp admin-merges it] → osp refuses while
  such a pull request is open, and merges only its own branch at the checked commit with nothing but the records
  changed (D11).
- [Moving a promoted app would drop its staging or production deployment] → refused; promoted apps need a platform
  migration, documented in `docs/osp-cli.md` and the capstone retrospective.
- [A transfer needs rights in two team namespaces] → checked before any change; the guide names the identities that
  have them (members of both groups, a platform engineer or the admin).
- [Live verification creates a public repository] → it reuses one fixed smoke app (`osp-smoke-api`) on every run
  and never deletes repositories; deletion stays a manual owner action.
- [uv 0.12 on the workstation and 0.13 in the recipes disagree about `uv.lock`] → project commands run only through
  the recipes (pinned uv, `required-version`); a direct `uv tool install` does not read the lock.

## Migration Plan

New tool, no data migration. Roll out by merging (after the earlier changes are archived), running `just install-tools`, `just install-desk-tools` and
`just install-osp` on the workstation, then `just open-tunnels openchoreo` (or `just open-portal`),
`just login-occ` and `osp doctor`. Roll back with `uv tool uninstall osp-cli`; apps already created stay valid
because every record `osp` writes is plain platform data (repository files, topics, OpenChoreo resources).

## Open Questions

- Which layer should own the apps' identity settings per environment (the golden-path type or `platform-core`), so
  `osp` can drop its `OIDC_*` defaults.
- Whether a later change should add `osp app promote` on top of `occ component deploy --to`, once
  `progressive-delivery` has settled how releases are recorded.
- Whether `--format github` (workflow annotations) is worth adding when app repositories run `osp validate` in CI.
