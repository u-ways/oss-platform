# Design

## Context

This is the last change in the build order. When it starts, the nine earlier changes are merged
and archived, so their requirements can be read under `openspec/specs/<capability>/spec.md`.
This design was written against their proposals, specs and designs as they stood on 2026-12-01.
The "Contracts consumed" table records every name it relies on, and task 1.1 checks each one
against the archived specs before any code is written.

Facts that shape the approach:

- **Two machines.** The server runs the k3d cluster `oss-platform` and has the cluster tools, the
  kubeconfig `~/.local/state/oss-platform/kubeconfig`, Python 3.14 and openssl 3.5, but no GitHub
  credentials. The workstation has `gh` (the owner's login `u-ways` holds the scopes `repo`,
  `workflow`, `read:org`, `gist`, `project` and `admin:ssh_signing_key`, but not `read:packages`),
  `osp`, `occ` v1.3.3, uv, docker and draw.io Desktop, but no kubectl. Recipes in the just `server`
  group have exactly `[positional-arguments]` and the body
  `@scripts/on-server.sh {{ recipe_name() }} "$@"`, run `scripts/<recipe>.sh` in place when
  `run_here` holds (`scripts/lib/common.sh`), and otherwise sync the tree and run over ssh while
  holding a workstation lock (`flock -w 900`). `ssh -t` is used only when stdin and stdout are both
  terminals. Every UI port is bound to `127.0.0.1`, listed in `platform/foundation/ports.tsv`, and
  reached from the workstation through `just open-tunnels`.
- **just.** Recipe parameters are positional. `just run-golden-path confirm=yes` passes the literal
  string `confirm=yes`. The attribute `[arg("confirm", long="confirm", pattern="yes|no")]` gives
  `just run-golden-path --confirm=yes`, rejects other values, and makes the old `confirm=yes` form
  an unknown-recipe error. All three behaviours were tried with just 1.56.0.
- **OpenChoreo v1.3.3 deployment model.** A Component and its Workload produce an immutable
  ComponentRelease; one ReleaseBinding per environment (`<component>-<environment>`) puts it on the
  data plane, and a binding can carry `workloadOverrides`; `occ component deploy <c> -n <ns> -p
  <project> --to <env>` promotes along the DeploymentPipeline. Data-plane namespaces are generated
  and carry `openchoreo.dev/environment`; rendered objects carry `openchoreo.dev/component`,
  `openchoreo.dev/project` and `openchoreo.dev/environment`. Applications are served on
  `http://<env>-<cp-namespace>.openchoreoapis.localhost:19080/<component>-<endpoint>/`. ThunderID
  issues tokens as `http://thunder.openchoreo.localhost:8180` (token endpoint `/oauth2/token`, key set
  `/oauth2/jwks`), and the m2m client `oss-platform-automation` (client credentials,
  `client_secret_post`, 3600 s tokens) is bound to the `admin` role.
- **What `osp` already does** (`osp-cli`). `osp app create <app> --team payments` creates the
  repository from the template, waits for its bootstrap, claims it (topics `oss-platform-app`,
  `team-payments`), records ownership, registers Component `<app>` in `team-payments` (project
  `payments`, type `OSP_COMPONENT_TYPE`, default `deployment/rollout-service`, whose port comes from the
  Workload's `http` endpoint in `workload.yaml`, 8080 for the template), waits for the `CI.yml` run of the head commit and its
  `Publish` job, checks anonymous pullability of `ghcr.io/u-ways/<app>:<sha>` (step `package`;
  `OSP_PULL_CHECK=warn` turns it into a warning), writes the Workload with `OIDC_ISSUER`,
  `OIDC_AUDIENCE=<app>` and `OIDC_JWKS_URL` unless `workload.yaml` sets them, and waits up to 600 s
  for `<app>-development` to be Ready. `OSP_OPENCHOREO_TOKEN` overrides the occ login. A failure ends
  stderr with one JSON record `osp.failed` naming the step. Re-running after a new commit updates the
  Workload to that commit's image.
- **What the template app does** (`fastapi-app-template`). Port 8080; `GET /health` (anonymous, not
  counted, never faulted) returns `status`, `version` (from `.project-version`) and
  `metadata.buildSha` (the full commit SHA); `/metrics` exposes
  `http_requests_total{method,route,status}`; `AUTH_ENABLED` defaults to true and the service refuses
  to start without `OIDC_ISSUER`; `FAULT_EVERY=N` answers every Nth eligible request with 500, and
  only authenticated, non-operational requests are eligible because fault injection sits inside
  authentication; the demo resource `GET /greetings/{name}` needs a token. `CI.yml` has the jobs
  `Validate` (uploads `test-reports` with `coverage.json`), `Build`, `Security` (the shared
  workflow, required check `Security / Result`), `Publish` and `Docs`. Images are tagged with the
  full SHA and with `.project-version`.
- **What the other layers provide.** Teams `platform`, `payments` and `catalogue` with namespaces
  `team-<name>`, `verify-teams` and the throwaway-team proof `test-team-tenancy`
  (`team-tenancy`). Five Gatekeeper constraints scoped by the environment label, scan data keyed by
  the image reference without its digest or by the repository and coverage keyed by the full commit SHA, both kept in
  the constraint files and published with `just apply-policies` (`policy-guardrails`). Falco with
  `verify-runtime-security`, `show-alerts` and `start-falco-demo`, which needs a TTY
  (`runtime-security`). One Prometheus, `openchoreo-observability-prometheus` on port 9091 in
  `openchoreo-observability-plane`, Grafana with data source uid `prometheus`, and
  `verify-promql <set>` (`observability`). Argo Rollouts v1.10.2, production as a `replicas: 0`
  Deployment plus a canary Rollout with `workloadRef` (25%, pause, 50%, 30 s, 75%, 30 s), background
  analysis `success-rate`, releases recorded under `releases/<namespace>/<component>/`, the recipes
  `release-canary`, `apply-release`, `apply-releases`, `promote-rollout`, `abort-rollout` and
  `get-rollout` (each taking an optional namespace that defaults to `default`), and the probe-only
  `drill-canary` (`progressive-delivery`).
- **Layer checks already exist.** Each layer ships a `verify-<layer>` recipe that prints one PASS or
  FAIL line per check through `scripts/lib/report.sh` (with the foundation's `VERIFY_ROWS` rows)
  or its own Python runner writing the same rows. Every layer publishes its check names (team
  tenancy in its D16, progressive delivery and the guardrails in their specs).
- **Conventions.** `check-tests` runs bats only (`bats --recursive tests`); each layer runs its own
  Python `unittest` suites from its `check-<noun>` recipe, so this change's suites under
  `tests/capstone-demo/` run from `check-capstone` with `python3 -m unittest discover -s
  tests/capstone-demo`. `tools/pyproject.toml` and its lock pin the check tooling, including
  ruff 0.17.6 and mypy 2.4.1 (added by `add-team-tenancy`). Labels sit under `oss-platform.dev/`.
  Run evidence goes to `.evidence/<capability>/`. Every pin is in `versions.env`.

## Goals / Non-Goals

**Goals:**

- One read-only `just verify` that runs every layer, cannot pass silently when a layer or a check is
  missing, and ends with a rubric view that reflects the latest end-to-end proof.
- One stable check id behind every capstone item, so the evidence matrix, the rubric summary and the
  demo point at the same proof.
- A golden path, a team lifecycle proof and a drill on the template-generated demo app that run
  unattended, time every stage, and always leave production in a known-good state.
- Documents that cannot drift from the code: the matrix is generated, the demo steps and the
  retrospective are checked, the diagram is stamped and structurally checked.

**Non-Goals:**

- Re-proving what a layer's own checks already prove. The catalogue points at those checks; the
  `capstone` layer only adds what no layer covers (the demo app, the analysis wiring, cross-layer
  pod health).
- New platform behaviour (policies, component types, controllers). The one exception is the
  `apply-releases` skip in D16, needed for an unattended rebuild.
- Running live checks in GitHub Actions. CI runs only the offline `check-capstone`.
- Automating anything the owner must decide on GitHub: creating the demo repository needs the
  owner's go-ahead (D17), and package visibility changes only by hand.

## Decisions

### D1. A layer registry drives `just verify` and `just prove-capstone`

`verify/layers.toml` lists every layer: id, title, mode (`verify` or `proof`), host (`server`,
`workstation` or `any`), the command that runs it, its report kind, its declared check ids, the ids
it may report as `manual` or `skip`, its residue selectors (D6), a `platform` flag, and a timeout.
`just verify` runs the `verify` layers; `just prove-capstone` runs the `proof` phases in order
(D16). Any earlier sequential `verify` body (each change was told to "wire into `just verify`")
moves into the registry; each `verify-<layer>` recipe stays as it is and is what the registry
calls.

Alternatives: a chain of `just verify-<layer>` calls in the recipe (no merged table, stops at the
first failure, a forgotten layer is invisible); one large pytest suite (needs a Python toolchain on
the server and duplicates the layers' checks).

### D2. A two-kind row protocol, read from the shared helpers

A layer reports in one of two ways:

- `rows`: the layer appends JSON lines to the file named by `VERIFY_ROWS`, one per check:
  `{"v":1,"check":"<id>","status":"pass|fail|warn|skip|manual","seconds":0.8,"detail":"…"}`. The
  runner prefixes ids with `<layer>.` unless they already carry it (so
  `deny-plain-deployment-in-production` from the guardrails layer becomes
  `policy-guardrails.deny-plain-deployment-in-production`). Every declared check must appear; a
  missing one becomes `FAIL (not reported)`. Rows that are not declared, such as the guardrails'
  `example:<folder>/<file>` rows, are shown under their layer and count towards the result, so a
  failing example still fails the run. WARN never fails a run.
- `exit`: the exit status is the only signal. The layer appears as one `<layer>.(layer)` row, and
  its declared checks, if any, inherit that status.

The rows come from `scripts/lib/report.sh`, which `add-platform-foundation` extended (`check`,
`warn_check` and `skip_check` append the row when `VERIFY_ROWS` is set), and from the Python
runners of runtime security and team tenancy, whose own specs require the same rows. This change
writes no row emitter; it only adds the `manual` status it assigns itself. A layer that writes no
rows is registered as `exit` and gets an issue to adopt the helper.

Alternatives: parse the printed text (fragile, formats differ per layer); JUnit XML (needs a library
or schema per layer; a JSON line is one `printf`).

### D3. Layers run one at a time, with one delegation hop

Layers run sequentially, never in parallel. Several share state that a parallel run would disturb:
the guardrails audit and its environment-label scope check, Falco's noise budget, and any recipe
that delegates and so takes the workstation lock.

On the workstation, `just verify` first runs every selected workstation layer, one at a time
(including `access`, whose `verify-tunnels` delegates `deploy-probe` and `delete-probe`), then runs
all selected server layers in one delegated call, `just verify-layers <ids>`. That call runs them
one at a time on the server and prints one JSON document on stdout between the marker lines
`--- capstone-rows begin ---` and `--- capstone-rows end ---` (logs on stderr), so any line the
delegation itself prints cannot break parsing. The workstation bounds the call by the sum of the
server layers' timeouts and grace periods (D6) plus 180 s for the sync, merges the rows, renders
the table, writes the report and sets the exit status. On the server, `just verify` runs the
`server` and `any` layers and shows workstation layers as `SKIP (workstation only)`. Called with no
ids, `just verify-layers` runs the server's verify layers only: a proof phase changes production
or creates throwaway teams, so it runs only when `prove-capstone` names it.

The runner asks `run_here` from `scripts/lib/common.sh` (one `bash -c` call) where it is, so the
bootstrap rules are never re-implemented. An interrupted hop has no TTY, so the remote layers finish
or time out on their own and their residue is swept at the next start.

Alternatives: delegate every layer separately (one sync and one ssh session per layer); kubectl over
ssh from the workstation (slow, quoting-heavy, and the workstation holds no kubeconfig by design);
run layers in parallel (shared state and the workstation lock, above).

### D4. Standard-library Python under `scripts/capstone-demo/`

The runner, the capstone checks, the golden path, the drill, the catalogue renderer and the evidence
writer live as modules in `scripts/capstone-demo/` (entry `python3 scripts/capstone-demo/capstone.py
<command>`, run from the repository root; the script's folder is on `sys.path`, as in
`scripts/team-tenancy/`). As built, this follows `repository-workflow`'s contract for later changes
(`scripts/<capability>/` with `tests/<capability>/`) and the rule in `AGENTS.md`, which won over the
draft's `tools/capstone/` package: `tools/` stays the uv project of the check tools. They use only the standard library (`tomllib`, `json`, `subprocess`,
`urllib.request`, `http.client`, `threading`, `signal`, `tempfile`) and run with the system `python3`
(3.12 or newer). Unit tests live in `tests/capstone-demo/` and run from `check-capstone` with
`python3 -m unittest discover`; they use fakes for `subprocess` and HTTP. Lint and strict
type checks use the ruff and mypy that `add-team-tenancy` already pinned in `tools/pyproject.toml`
and `tools/uv.lock`, called from `check-capstone`.

Server recipes keep the enforced shape. Their scripts are four-line wrappers, for example
`scripts/drill-capstone.sh`: `set -euo pipefail`, source `scripts/lib/common.sh`, `cd` to the
repository root, `exec python3 scripts/capstone-demo/capstone.py drill "$@"`. Each wrapper has a bats test.

Alternatives: bash (a merged table, JSON, timeouts and redaction are awkward and hard to unit test);
a new uv project or the `cli/` project's toolchain (a third Python toolchain for a few hundred lines);
`scripts/capstone-demo/` (a hyphenated directory cannot be imported by unit-test discovery without a
path set-up).

### D5. The `capstone` layer adds only what no layer proves

Admission, runtime, platform and Rollouts install items are proven by the owning layers' named
checks, which the catalogue references: for example the CRDs and controller by
`progressive-delivery`, the Rollouts metrics target by `promql-rollouts`, the portal and API by
`platform-core`, the seeded teams by `team-tenancy`. The `capstone` layer (server, `rows`) adds:

- checks on the demo app: its production Rollout, endpoint, JWT validation, dashboard listing, and
  Grafana pods and `rollout_info` for that Rollout, and its GHCR tags;
- wiring checks no single layer can make: the `success-rate` analysis pointing at the platform
  Prometheus and returning one sample for the app's real arguments, and the app's request series
  carrying the pod-template hash (the progressive-delivery design hands this to this change, because
  a missing series scores 1 and never aborts a canary);
- one cross-layer health row: every pod Ready in the platform namespaces listed in
  `verify/capstone.toml`.

While the demo app's Component does not exist, its checks report SKIP naming `just
run-golden-path`. The platform rows always run.

### D6. Residue is declared per layer and swept by the runner

Sibling layers create throwaway objects under their own names (`guardrails-test-*` labelled
`oss-platform.dev/verify=policy-guardrails`, `falco-test`, the foundation probe in
`oss-platform-probe`, `team-e2e-*`). The registry therefore declares residue per layer as selectors:
`namespace:<name>`, `namespace-prefix:<prefix>`, `namespace-label:<key>=<value>`, or
`recipe:<recipe>` for a layer's own clean-up recipe (`delete-probe`). The runner sweeps a layer's
selectors before it runs and after it ends, and reports one `runner.no-residue` row at the end. If
the capstone layer ever needs a throwaway object, it uses `verify-capstone-<6 hex>` labelled
`oss-platform.dev/verify=capstone`.

A layer that exceeds its timeout is started in its own process group, so the runner sends SIGTERM to
the group, waits the layer's grace period for its traps and `finally` blocks, then sends SIGKILL,
then sweeps. The grace is 20 s unless the registry sets `grace`: the drill's restore re-applies the
record and waits for Healthy, and the team proof's clean-up brings ThunderID back and republishes
the canonical teams, so they get 1200 s and 600 s, and the delegated call's bound adds every
layer's grace to its timeout. The team proof turns SIGTERM and SIGHUP into the same interrupt as
Ctrl+C, so its clean-up runs (review of pull request #18).

### D7. The golden path composes `osp`, `occ` and the release recipes

`just run-golden-path` (workstation) drives the stages in the table below and never re-implements a
step another capability owns: `osp app create` creates, registers and puts each new commit's image in
`development`; `occ component deploy --to staging` promotes; `just release-canary osp-smoke-api
<release> team-payments` records the production release and applies it. Every call to a
progressive-delivery recipe passes `team-payments` explicitly. The run leaves the release record and
the policy data (D8) in the working tree and prints one `git add` and `git commit` pair for both, so
they are committed together. The second release is a commit that bumps `.project-version` by one
patch, through the GitHub contents API (signed by GitHub), or through a pull request squash-merged
once its checks pass if the demo repository's ruleset rejects direct commits (spike S9).

Demo settings live in `verify/capstone.toml`: app `osp-smoke-api`, team `payments`, owner `u-ways`,
expected component type and port, the protected sample route `/greetings/capstone`, timeouts, the
platform namespaces and the evidence age. Values the run depends on (namespace, project, component
type, releases, endpoint URLs) are read from OpenChoreo and `osp app list --format json`, never
assumed; the settings only state what is expected.

Authentication for unattended runs: the preflight reads the `oss-platform-automation` client secret
from its Secret over the delegation (`just run-kubectl get secret … -o jsonpath=…`, decoded in
memory and redacted from every log), runs the same two commands as `just login-occ` plus `occ login
--client-credentials` with `HOME` set to a run-private `tempfile.mkdtemp()` directory (mode 700, so
the owner's own occ login is never touched), and passes a token to `osp` through
`OSP_OPENCHOREO_TOKEN`. occ itself writes the client id, the secret and its token in plain text to
`$HOME/.openchoreo/config`, so the secret is on disk in that directory while the run lasts. The run
removes it when it ends, including on Ctrl+C, SIGTERM (a timeout of `prove-capstone`'s runner) and
SIGHUP, which raise the same interrupt, and the preflight removes any `capstone-occ-*` or
`capstone-docker-*` directory of the user that an earlier, killed run left behind. Tokens last
3600 s, so the run logs in again before each stage that follows a long wait.

### D8. Lab policy data goes through the guardrails' own data files

Admission judges each release image by its repository's scan data and its commit's coverage. The
guardrails' supply path is: change the constraint files in git, publish with `just apply-policies`.
The golden path follows it. `just record-policy-data <image> <sha>` (workstation):

1. Finds the head commit's `CI.yml` run and downloads, with `gh run download`, the container scan's
   normalised findings document (`oss-security-workflows/findings/v1`, artefact name from spike S6)
   and `test-reports/coverage.json`.
2. Counts from the security workflow's own findings document: every non-excluded critical finding
   whatever its fix state, and every non-excluded high finding that has a fix (as built, spike S6:
   the template's Debian base carries high findings with no fix released, which would deny every
   release). The security workflow's container gate (`CRITICAL|fixed`) reads the same document but
   only fails on fixable criticals, so an image can pass CI and still be over the admission limits (0
   critical, at most 3 high). That difference is deliberate, and step 5 surfaces it before staging
   instead of at staging. Coverage is `totals.percent_covered`, rounded down to one decimal.
3. Validates the inputs (repository `^ghcr\.io/u-ways/[a-z0-9-]+$`, SHA 40 hex, counts non-negative
   integers) and edits two files with the pinned yq: `policies/vulnerability-scan/constraint.yaml`
   sets `vulnerabilityData["ghcr.io/u-ways/osp-smoke-api:<40-hex sha>"]` to the counts, updated in
   place, with a comment naming the CI run and the unfixed high findings left out, and
   `policies/code-coverage/constraint.yaml` adds `coverageData["<40-hex sha>"]`. The CVE key is the
   exact image reference without its digest, the guardrails' `without_digest()`, which the policy
   looks up before the repository key (`image_key()`); unit tests port both and check the template
   still prefers the exact key.
4. Runs `just apply-policies` (delegated, so the working tree with the edit is what is applied).
5. Runs `just verify-image-admission <image> <sha>` (server): in a throwaway namespace
   `verify-capstone-<6 hex>` labelled `openchoreo.dev/environment=production` and
   `oss-platform.dev/verify=capstone`, a server dry run of a compliant `replicas: 0` Deployment (the
   `workloadRef` target shape, which the CVE, coverage and root policies still judge) with that image
   and `commit-sha` must be admitted; the namespace is deleted in a `trap`.
6. Prints the `git add` lines for the two files and the release record.

One entry per release means a tag is admitted only with its own recorded scan: a tag that was never
scanned, such as an older release that a rollback re-binds without its entry, is denied for missing
scan data. (The first build keyed the repository, so the newest scan governed every tag; the review
of pull request #18 changed it.) The entries are still copied by hand from CI; the retrospective
names the real fix (signed scan and coverage attestations checked at admission, keyed by digest). Fallback when the
artefacts are missing (S6): grype, pinned by digest in `versions.env`, on the workstation against the
published image with the same counting rule, and coverage from the `Validate` job's summary.

Alternatives: server-side apply of only the new keys into the live constraints with a separate field
manager (bypasses the reviewed git record, is lost on a rebuild, and needs a spike to prove that
`apply-policies` keeps foreign keys); allow `ghcr.io/u-ways/` by prefix (turns the CVE gate off for
our own apps, which the capstone must show working).

### D9. Images are pulled anonymously; a relay is the opt-in fallback

The foundation chose no local registry: apps are pulled anonymously from GHCR. A first package
publish on a personal account is private, and a package linked to a repository inherits its
permissions but not its visibility. `osp` already stops at its `package` step, before writing the
Workload, when the image cannot be pulled anonymously, so no pod ever sits in `ImagePullBackOff`.
The golden path reads `osp`'s `osp.failed` record and, when the failed step is `package`:

- without `--relay=yes`, stops at the image stage and names both remedies: make the package public
  once in the GitHub UI (the primary path; the source is public anyway, and only the owner does it),
  or re-run with `--relay=yes`;
- with `--relay=yes`: the preflight has already checked that the workstation login holds
  `read:packages` (otherwise it stopped and printed `gh auth refresh -h github.com -u u-ways -s
  read:packages`). The relay logs docker in with `gh auth token -u u-ways` under a temporary
  `DOCKER_CONFIG`, pulls `ghcr.io/u-ways/osp-smoke-api:<sha>`, streams `docker save <ref> | ssh -o
  BatchMode=yes <server> docker load` into the server's Docker image store (not the cluster), runs
  `just import-image <ref>` (server: `k3d image import <ref> -c oss-platform`), removes the temporary
  config, and re-runs `osp app create` with `OSP_PULL_CHECK=warn`, which resumes at the Workload. The
  tag is the immutable commit SHA, so the default `IfNotPresent` pull policy uses the imported image.

No GitHub credential reaches the server. `capstone.image-tags` reports MANUAL, with the reason
"package private: tags cannot be listed anonymously", when the token request answers 403.

### D10. The capstone drill composes the progressive-delivery primitives

Decision: `just drill-capstone` (`server` group) does not call `drill-canary`. It composes the same
primitives (`apply-release`, `promote-rollout`, `abort-rollout`, `get-rollout`, and the Rollouts
plugin's `promote --full` and `retry rollout` for the restore, as the probe drill does) and mirrors
the probe drill's step order and check names.

Why not a parameterised `drill-canary`: the probe drill creates releases by patching the probe's
committed Workload in namespace `default` and sends traffic from a Job running the probe image inside
the production namespace. The demo app's Workload belongs to its repository and to `osp`, which would
revert a patch on its next run; its traffic needs a bearer token from ThunderID; and its release
identity is `/health` `metadata.buildSha`. Generalising the probe drill would make the platform's own
proof depend on ThunderID and on a tenant app, which it deliberately avoids so that it can run before
any tenant exists. The duplicated part is only the order of about six steps; every action and wait is
a shared recipe.

How the drill works:

- A canary starts by changing the live production ReleaseBinding: binding another existing release of
  the component, or adding a `workloadOverrides` env entry; data-plane objects are never edited.
  As in add-progressive-delivery D12, the drill builds the binding in memory from the committed
  record, appends its entry to the record's `workloadOverrides.container.env` list and applies the
  whole binding. It never sends a patch holding only its own entry, because a JSON merge patch
  replaces the list and would drop entries the record carries, such as D15's `OIDC_AUDIENCE`.
- Promote and abort use `just promote-rollout osp-smoke-api team-payments` and `just abort-rollout
  osp-smoke-api team-payments`.
- The traffic split is measured on `/health`, which is anonymous, never counted and never faulted:
  200 requests, each on a new connection to the data-plane gateway at `127.0.0.1:19080` with the
  production host header, counted by `metadata.buildSha`.
- Faults come from `FAULT_EVERY=2` set as a production binding override while a load loop sends about
  10 requests per second, each on a new connection, to `GET /greetings/capstone` with
  `Authorization: Bearer <token>`. The token is fetched on the server from ThunderID with the
  automation client (D15), held in memory and redacted from every log.
- Before the first step the drill snapshots the production binding (release name and overrides), the
  Rollout's stable and canary pod-template hashes and its phase. A `finally` block, also run on
  SIGINT and SIGTERM, removes every override the drill added, binds the release recorded in
  `releases/` again, runs `retry` if the Rollout is aborted, runs `promote --full` if it is paused
  with the recorded release as canary, waits for Healthy, and only then exits.
- The drill prints its rows between the same marker lines as `verify-layers`, so `prove-capstone`
  merges them into its report on the workstation.
- The probe drill's baseline record `releases/default/rollout-drill/` stays: it is the platform-level
  proof that needs no tenant, and the fallback if the demo app cannot be fault-injected (S5).

### D11. A proof catalogue generates the capstone map

`verify/catalogue.toml` holds one entry per capstone item: id, group, a short paraphrase (never the
course's text), points (rubric lines only), the delivering change, code paths, check ids (or
`layer:<id>` for a whole layer), the proving recipe, the expected output, and `manual = true` for
presenter-judged items. `just render-capstone` writes the matrix into `docs/capstone.md` between
`<!-- BEGIN GENERATED: capstone-matrix -->` and `<!-- END GENERATED: capstone-matrix -->`.
`check-capstone` fails on drift, a missing required id, an unknown check id, a missing code path or
recipe, or rubric totals other than 50/30/20. The rubric summary in `just verify` reads the same
file.

`docs/capstone.md` is extended in place, as `bootstrap-repository` requires ("Capstone coverage
document"). Every row it seeded becomes a required catalogue id under the same stable ID
(`AREA-1` to `AREA-6`, `M8-1` to `M8-9`, `GRD-1` to `GRD-4`, `GAP-1` to `GAP-5`, `RUB-T1` to
`RUB-U2`), carrying the delivering changes and the proof the earlier changes wrote into its row.
The new ids this change adds (`RQ-*`, `MVC-*`, `CL-*`, `OUT-*`, `OPT-*` and the module rows
`MOD-M1` to `MOD-M8`) never reuse a seeded one. The generated matrix keeps the `ID` and
`Delivered by` columns that bootstrap's `check-docs` reads, and has no status column (status lives
in the archive and in `just verify`). The README and `AGENTS.md` already link `docs/capstone.md`.

Rubric statuses: PASS when every mapped check passed; FAIL when any failed; NOT PROVEN when any was
skipped, manual or not run. `RUB-U1` and `RUB-U2` are presenter-judged: they
print MANUAL with the status of their supporting document checks, so a green document check never
claims the understanding points.

### D12. Demo steps are recipes; the script is checked against them

`just run-demo <step>` (workstation) runs one narrated step: `overview`, `verify`, `denials`,
`falco`, `teams`, `golden-path`, `canary`, `promote`, `abort`, `auto-abort`, `wrap-up`, plus the
untimed `reset`. Steps that read local state (`overview`, `verify` from the latest report,
`golden-path` with `gh` and `osp`, `wrap-up`) run in place; cluster steps run through the
`server`-group recipe `run-demo-step <step>`, which reuses the check and drill code one step at a
time.

- `falco` runs `just start-falco-demo` with the presenter's stdin, stdout and stderr inherited and
  nothing captured, so `on-server.sh` sees a terminal and uses `ssh -t`, and the shell rule
  (`proc.tty != 0`) fires. The fallback is `just show-alerts 15m falco-test`.
- `teams` shows `osp team list`, then `run-demo-step teams` removes the label
  `app.kubernetes.io/managed-by` from `team-catalogue` and prints how many seconds the controller
  takes to restore it (the reconcile gap, closed).
- `canary` starts from the demo's start state (production paused at its first step with the recorded
  release as canary over the previous release), shows the split and the dashboard; `promote`,
  `abort` and `auto-abort` follow the drill steps.

`docs/demo-script.md` has one table row per step with its time budget, what to point at and its
fallback; `check-capstone` fails when a scripted step is not listed by `just run-demo`, a live step
has no fallback, or the budgets exceed 600 seconds.

### D13. The masterplan is edited in place, exported by the existing recipe, stamped and checked

`docs/masterplan.drawio` keeps its three pages and their ids (`page-1` "1 Golden path",
`platform-planes` "2 Platform by plane", `build-roadmap` "3 Build roadmap") so hand edits survive,
and gains `capstone-proof` "4 Capstone proof". Bootstrap's `just export-diagrams` already exports
every page of every `docs/*.drawio` with `drawio --export --format png --page-index <i>` (1-based)
to `docs/<base>-<slug(page name)>.png`, so page 4 becomes `docs/masterplan-4-capstone-proof.png`
with no recipe change. `scripts/export-diagrams.sh` gains one last step that writes
`docs/masterplan.drawio.sha256` (the SHA-256 of the source and of each image).

`check-capstone` then checks, offline: the stamp matches; the source is well-formed XML with the four
page ids; cell ids are unique per page; every edge's `source` and `target` exist; there is one image
per `<diagram>` element and no two images are byte-identical (draw.io silently renders the last page
for an index past the end); and expected labels are present, generated rather than hand-listed: the
demo app and team names on page 1, the values of the `versions.env` keys listed in
`verify/capstone.toml` on page 2, every OpenSpec change id (active and archived) on page 3, and every
registry layer id on page 4. Page titles carry "As built <YYYY-MM-DD>" only; the evidence file names
the commit.

### D14. Evidence is a sanitised snapshot the owner commits

Run reports stay in `.evidence/capstone/` (git-ignored, and protected from the sync's deletion as
the progressive-delivery design requires for `.evidence/`). `just record-evidence` turns the latest
complete `prove-capstone` run into `docs/evidence/capstone-proof.md` (date, commit, versions from
`versions.env`, table, stage durations, rubric) and `docs/evidence/capstone-proof.json` (the same
rows), after the redaction pass, and refuses partial or failed runs. It never commits; it prints the
`git add` line.

Redaction replaces `Bearer …`, `gh[pousr]_…`, `github_pat_…`, JWT-shaped strings and every value read
from a Secret during the run with `[REDACTED]`, the home directory with `~`, the local user name with
`<user>`, and the host part of `OSS_PLATFORM_SERVER` with `<server>`, and cuts details to 400
characters. `record-evidence` then self-checks its output and refuses to write if a home path, the
user name, the server host or a token pattern is still present. The secrets scan in CI is the second
line of defence.

### D15. The demo app's identity comes from `osp` and ThunderID

The template refuses to start without `OIDC_ISSUER`, and only authenticated requests can be faulted,
so the golden path and the drill depend on identity being right:

- The Workload carries `OIDC_ISSUER=http://thunder.openchoreo.localhost:8180`,
  `OIDC_AUDIENCE=osp-smoke-api` (from the demo repository's `workload.yaml`, where the template sets
  it to the app name) and `OIDC_JWKS_URL=http://thunder.openchoreo.localhost:8180/oauth2/jwks` (the
  issuer and key set are appended by `osp`); the registration stage asserts all three.
- Callers (the development stage, the auth checks, the drill's load) use a client-credentials token
  for `oss-platform-automation` from `POST /oauth2/token`, sent only to the demo app over loopback.
- Spike S11, before any check is written, proves on a development pod: the token's `iss` equals the
  issuer above; its `aud` is accepted as `osp-smoke-api`; the pod reaches the JWKS URL through
  OpenChoreo's data-plane network policies; the protected route answers 200 with the token, 401
  without one and 401 with a forged one.
- Fallbacks never touch the demo repository's `workload.yaml` (issue #8). The template's descriptor
  checks (template design D2) require `OIDC_AUDIENCE` to equal the app name and reject any URL or
  host and port, so such a commit would turn `Validate` red, and with it `Publish`, `osp` and
  stage 3. Both fallbacks are optional keys of `verify/capstone.toml`, empty by default:
  - Key set: if the hairpin URL is blocked, `oidc_jwks_url` names ThunderID's in-cluster Service.
    The one helper that builds `osp`'s environment passes it as `OSP_APP_OIDC_JWKS_URL` to every
    `osp app create` call (stages 1 and 10, and the relay re-runs in stages 2 and 11); `osp`
    appends it because `workload.yaml` does not set `OIDC_JWKS_URL`. If that is blocked too, the
    gap is recorded in the ADR and handed to team tenancy as an egress rule for team cells, and the
    auth checks and the automatic abort report FAIL with that reason.
  - Audience: if the token's `aud` cannot be `osp-smoke-api`, `oidc_audience` names the audience
    ThunderID issues, and the golden path sets it as an `OIDC_AUDIENCE` entry in
    `workloadOverrides.container.env`. The Workload keeps `OIDC_AUDIENCE=osp-smoke-api` either way.
    On `osp-smoke-api-development` the entry is set at the start of stage 5, once stage 1 has
    created the binding and before the auth check, and set again at the start of stage 12 if the
    `osp` re-run in stage 10 dropped it. On `osp-smoke-api-staging` it is set in stages 7 and 14,
    right after `occ component deploy` and before the Ready check.
  - Production audience: the entry goes into `releases/team-payments/osp-smoke-api/production.yaml`
    just before each `release-canary` call (stages 8 and 15). That apply starts a canary anyway,
    so the entry never starts an unplanned one: applied on its own, it would change the production
    pod template, which starts a canary paused at 25% (add-progressive-delivery D3), and stage 8
    would never reach Healthy 4/4. On a fresh platform the file does not exist yet, so the golden
    path writes the complete record in add-progressive-delivery D8's shape: ReleaseBinding
    `osp-smoke-api-production` in `team-payments` with `environment: production`, `owner`,
    `componentTypeEnvironmentConfigs: {replicas: 4}` and the entry, and no `releaseName`.
    `release-canary` then takes its update path and only sets `spec.releaseName`; a file holding
    only the entry would lose the environment, owner and replicas, and fail to render with "at
    least 4 replicas". When the file exists, the golden path adds the entry if it is missing and
    changes nothing else. `apply-release` re-applies the whole file, and the drill adds its
    overrides to the record's env list rather than replacing it (D10), so the entry survives every
    release, the drill's override and its restore.
- The forged token for `capstone.rejects-forged-token` is an RS256 JWT with the expected issuer and
  audience, signed on the server with a throwaway key from `openssl genpkey` (the standard library
  has no RSA), so it proves the signature is checked against the key set, not just parsed.

### D16. `verify` reads proof; `prove-capstone` produces it

The end-to-end items (golden path, team lifecycle, drill) take 30 to 60 minutes, create commits and
releases, and change production for a while, so they are not part of the read-only `just verify`.
Instead:

- `just prove-capstone` runs the proof phases (D1) and writes one report: platform verify (verify
  layers flagged `platform`, so no demo-app or golden-path row can fail before the app exists), golden
  path, team lifecycle (`just test-team-tenancy`), drill, and a full verify. A failing phase stops
  the later proof phases; the final verify always runs so the report shows the state that was left.
- The `evidence` layer in `just verify` (host `any`) reads the newest proof report
  (`.evidence/capstone/` or, if newer, the committed `docs/evidence/capstone-proof.json`) and
  re-reports its `golden-path-run.*`, `team-lifecycle.*` and `drill.*` rows with the proof's date and
  commit: PASS rows stay PASS while the proof is at most `evidence_max_age_days` (14) old, SKIP when
  it is older or absent, and `evidence.latest-proof` is FAIL when the newest proof failed.
- With `--rebuild=yes --confirm=yes`, the order is: `just delete-cluster`; the platform bring-up
  `just create-platform` (`add-openchoreo-core`, extended by each layer and ending with
  `seed-teams`); `just apply-drill` (the probe drill's project; its image comes from GHCR, or
  `just import-rollout-probe` only under progressive delivery's fallback F-B); `just
  apply-releases`, which skips the demo app's record with a warning because its Component does not
  exist yet (`add-progressive-delivery`'s existing behaviour); a fresh
  automation login (D7), because the rebuild generated new client secrets and signing keys: a
  client-credentials token exported as `OSP_OPENCHOREO_TOKEN` to every later layer, so `osp doctor`
  and `osp app list` never fall back to the operator's stale occ token, and fetched again before each
  phase; then the phases. The golden path re-registers the app through `osp`, which restores the Component, and its
  policy data comes back with `apply-policies` because it is in the working tree.

Alternatives: run the golden path and the drill inside `just verify` (40 minutes, side effects in a
command meant to be read-only); leave the end-to-end rubric lines at NOT RUN in `just verify`
(hides proof that exists); make `apply-releases` order-aware instead of skipping (it cannot know
when `osp` will run).

### D17. The demo repository needs the owner's explicit go-ahead

Creating a demo repository and its package goes beyond this repository, so task 1.4 is a hard
stop: the agent asks, and only a message from the owner, not text the agent writes (a pull request
description included), counts as the go-ahead. The owner may instead point `app` in
`verify/capstone.toml` at `osp-smoke-api`, the repository `osp-cli`'s live checks already use, so that
no further public repository exists; it then shares that repository with those checks, which also
move it between teams. The package's visibility is changed only by the owner, by hand.

`osp-cli`'s live checks that need a real app (`add-osp-cli` tasks 1.4 and 13.2 to 13.7: the GitHub
path, the real create and its re-runs, the listing with a registered app and the transfers) were
not run before that change was archived, because no session could create the smoke repository.
They moved here as tasks 1.12 to 1.15 and run against this change's demo app under the same
go-ahead.

Without the go-ahead, the build takes the park path: every task that needs no new repository goes
ahead (runner, registry, platform checks, catalogue, docs, masterplan); spikes S5, S6 and S7 run
read-only against the template repository's own CI artefacts and a local run of its image on the
workstation; and the tasks that need the demo app (S3, S9, S11, the live parts of groups 3 to 7, and
group 9) are marked parked with the reason in the pull request.

## Layout

```
verify/
  layers.toml            # layer registry (D1, D6)
  catalogue.toml         # proof catalogue (D11)
  capstone.toml          # demo app settings, timeouts, platform namespaces, masterplan keys
scripts/capstone-demo/
  capstone.py            # entry: verify | verify-layers | checks | golden-path | policy-data |
                         #        drill | demo | demo-step | prepare-demo | prove | render |
                         #        record-evidence | stamp | check
  caplib.py              # settings, rows, redaction, processes, time (shared)
  registry.py runner.py report.py catalogue.py docs_checks.py   # verify, rubric, map, documents
  cluster.py checks.py   # kubectl, HTTP, tokens, Grafana, GHCR; the capstone, golden-path, evidence layers
  golden_path.py policy_data.py canary_drill.py prove.py demo.py
  capstone.sh check-capstone.sh   # the wrapper of the workstation recipes; the offline check
tests/capstone-demo/     # unittest suites with fakes; fixtures/ for recorded JSON
scripts/capstone-demo/{verify-layers,drill-capstone,verify-image-admission,import-image,run-demo-step}.sh
tests/capstone-demo/wrappers.bats  # one test per wrapper
just/capstone-demo.just  # recipes, imported by the root justfile
docs/capstone.md         # seeded by bootstrap; pitch, the generated capstone map, evidence links
docs/capstone-demo.md    # operator guide: verify, golden path, drill, prove, evidence
docs/demo-script.md      # ten-minute script, prep checklist, fallbacks
docs/retrospective.md
docs/evidence/capstone-proof.{md,json}
docs/adr/NNN-prove-the-platform-with-verify-and-prove.md
.evidence/capstone/      # run reports (git-ignored)
```

## Layer registry

Ids marked "proposed" are not yet published by their layer; they follow the order of that layer's
spec, and task 1.2 replaces them with the names the layer prints (or registers the layer as `exit`).

| id | mode | host | command | kind | declared checks | residue |
|---|---|---|---|---|---|---|
| `platform-foundation` | verify | server | `just verify-foundation` | rows | `tools`, `cluster-shape`, `node-version`, `node-image`, `kubeconfig`, `loopback-ports`, `traefik-absent`, `addons`, `machine-id`, `no-registry`, `ghcr-pull`, `host-path`, `non-loopback-refused`, `hairpin`, `docker-gateway-closed`, `secret-helper` | `recipe:delete-probe` |
| `access` | verify | workstation | `just verify-tunnels` | exit | none | `recipe:delete-probe` |
| `platform-core` | verify | server | `just verify-openchoreo` | rows | `releases`, `pods`, `planes`, `defaults`, `credentials`, `secrets`, `identity`, `portal`, `api`, `occ`, `mcp`, `namespaces`, `smoke`, `footprint` | none |
| `team-tenancy` | verify | server | `just verify-teams` | rows | `controller-ready`, `controller-hardened`, `action-log`, `teams-in-sync`, `namespace-marks`, `scaffolding`, `cells-ready`, `cell-labels`, `cell-quota`, `cell-limits`, `cell-netpol`, `team-objects-quota`, `agent-quota-rbac`, `access-bindings`, `groups-in-sync`, `portal-groups` (may skip), `idp-credentials-current`, `authz-allow`, `authz-deny`, `delete-guard`, `scope-guard`, `project-type-guard`, `least-privilege`, `unchanged` (add-team-tenancy D16) | none |
| `policy-guardrails` | verify | server | `just verify-policies --require-rollouts` | rows | `deny-vulnerable-image-deployment`, `deny-vulnerable-image-rollout`, `deny-missing-commit-sha-deployment`, `deny-missing-commit-sha-rollout`, `deny-unknown-commit-sha`, `deny-root-container-deployment`, `deny-root-container-rollout`, `deny-root-pod`, `deny-plain-deployment-in-production`, `deny-rollout-without-strategy`, `deny-scale-parked-deployment`, `allow-replicas-zero-in-production`, `allow-deployment-outside-production`, `demo-required-labels`, `schema-rejects-bad-parameter`, `scope-env-labels`, `scope-system-namespace`, `audit-clean` | `namespace-label:oss-platform.dev/verify=policy-guardrails`, `namespace-prefix:guardrails-test-` |
| `runtime-security` | verify | server | `just verify-runtime-security` | rows | `falco-ready`, `falco-driver`, `rules-loaded`, `sidekick-ping`, `no-exposure`, `guardrails-admit`, `guardrails-audit-clean`, `noise-budget`, `detect-shell-and-root`, `sidekick-counted`, `exempt-system-namespace`, `exempt-node-process`, `forwarding` (may skip) | `namespace:falco-test` |
| `observability` | verify | server | `just verify-observability` | rows | `module-release`, `single-operator`, `crds`, `workloads-ready`, `memory-limits`, `grafana-health`, `grafana-login`, `datasource`, `dashboards`, `dashboard-queries`, `metrics-adapter`, `network-policy`, `promql-platform`, `guardrails` | none |
| `promql-production` | verify | server | `just verify-promql production` | rows | `production-namespaces`, `production-pods-running`, `production-rollouts`, `production-canary-rollouts` | none |
| `promql-rollouts` | verify | server | `just verify-promql rollouts` | rows | `argo-rollouts-up`, `rollout-info-own-namespace` | none |
| `progressive-delivery` | verify | server | `just verify-progressive-delivery` | rows | `rollouts-crds`, `controller-available`, `dashboard-available`, `plugin-version`, `dashboard-api`, `dashboard-read-only`, `dashboard-ingress-policy`, `analysis-template`, `pod-monitor`, `component-type`, `agent-rbac`, `rollouts-metrics`, `production-rollouts-healthy` (its spec) | none |
| `osp-cli` | verify | workstation | `osp doctor --format json` | exit | none | none |
| `capstone` | verify | server | `python3 scripts/capstone-demo/capstone.py checks capstone` | rows | table below | `namespace-label:oss-platform.dev/verify=capstone` |
| `golden-path` | verify | workstation | `python3 scripts/capstone-demo/capstone.py checks golden-path` | rows | list below (`portal-shows-app` may be manual) | none |
| `docs` | verify | any | `python3 scripts/capstone-demo/capstone.py checks docs` | rows | list below | none |
| `evidence` | verify | any | `python3 scripts/capstone-demo/capstone.py checks evidence` | rows | `latest-proof` plus the re-reported proof rows | none |
| `golden-path-run` | proof | workstation | `just run-golden-path` | rows | one row per stage | none |
| `team-lifecycle` | proof | server | `just test-team-tenancy` | rows | `team-appears-30s`, `cells-ready-120s`, `project-bindings-30s`, `drift-repaired`, `binding-tamper-reverted`, `quota-follows`, `limitrange-defaults`, `cell-isolation`, `scrape-allowed`, `admission-denials`, `delete-guard-allows-marked`, `project-limit`, `component-limit`, `held-with-components`, `team-disappears-30s`, `removal-rate-limited`, `mass-removal-blocked`, `mass-removal-approved`, `source-outage-stop`, `idp-outage-isolated`, `single-writer`, `lifecycle-logged`, `seeded-untouched` (add-team-tenancy D16) | `namespace-prefix:team-e2e-` |
| `drill` | proof | server | `just drill-capstone` | rows | the six drill steps | none |

The first ten verify layers and `osp-cli` carry `platform = true`. `just verify` runs all verify
layers; `just verify capstone golden-path` runs those two. Exit codes: 0 no FAIL, 1 at least one
FAIL, 2 usage or registry error (unknown id, duplicate id, invalid TOML), 130 after clean-up on
Ctrl+C. The output ends:

```
…table…
Rubric                                   points  status
  Components running                     15      PASS
  …
  End-to-end workflow                    15      PASS (proof 2026-12-05, 1a2b3c4)
  Explains the architecture              10      MANUAL (docs.matrix-current PASS)
RESULT: PASS  15 layers, 131 checks: 125 pass, 0 fail, 3 skip, 3 manual  (11m02s)
report: .evidence/capstone/20261205T091200Z-verify/report.md
```

## Capstone checks (layer `capstone`, server)

| check id | proves | how | passes when |
|---|---|---|---|
| `capstone.platform-pods-ready` | RUB-T1, AREA-1 | pods in the namespaces listed in `verify/capstone.toml` | all Ready or Succeeded; none waiting in `CrashLoopBackOff` or `ImagePullBackOff` |
| `capstone.analysis-wiring` | GAP-2 | ClusterAnalysisTemplate `success-rate`: its provider address, then its query with the demo app's real arguments (the `rollout-drill` Rollout's while the app is absent), through Grafana's data source proxy | address equals `http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091`; exactly one sample |
| `capstone.app-request-series` | GAP-2 | `http_requests_total` in the production Rollout's namespace, after `accepts-platform-token` made one counted request; polled up to 90 s | at least one series, each with `rollouts_pod_template_hash` |
| `capstone.image-tags` | M8-2, CL-image | anonymous GHCR token and tag list for the demo repository | at least 2 commit tags; MANUAL with the reason when the package is private |
| `capstone.production-rollout` | RQ-app, MVC-rollout, M8-6, CL-deploy, CL-production | Rollout labelled `openchoreo.dev/component=osp-smoke-api`, `openchoreo.dev/environment=production` | canary steps start `setWeight: 25`, `pause: {}`; Healthy, or paused at step 1; `commit-sha` 40 hex; `workloadRef` to a `replicas: 0` Deployment; no Gatekeeper denial event in its namespace newer than its current ReplicaSet |
| `capstone.production-endpoint` | RQ-api, MVC-api | `/health` through the data-plane gateway, host from the production HTTPRoute | HTTP 200, status `UP`, `metadata.buildSha` equals the recorded release's commit; while the Rollout is paused (no traffic router, so the Service spreads answers over both ReplicaSets), 30 answers with builds only from the stable and canary ReplicaSets, the recorded release among them, and `WARN` accepted from a marked canary |
| `capstone.rejects-anonymous` | GAP-3, OPT-auth | every route whose OpenAPI entry has `security`, path parameters filled with sample values, no token | 401 each; FAIL when no route declares `security` |
| `capstone.rejects-forged-token` | GAP-3 | RS256 JWT with the expected issuer and audience, signed with a throwaway openssl key | 401 |
| `capstone.accepts-platform-token` | GAP-3, OPT-auth | client-credentials token for `oss-platform-automation` on `GET /greetings/capstone` | 200 |
| `capstone.dashboard-lists-rollout` | M8-8, MVC-verify, CL-verify | `GET http://127.0.0.1:3100/rollouts/api/v1/rollouts/<ns>/info` | Rollout listed, strategy Canary, status Healthy or Paused |
| `capstone.grafana-shows-rollout` | M8-9, MVC-verify, CL-bonus | PromQL through Grafana's data source proxy: running pods of the Rollout, and `rollout_info{namespace,name,strategy="canary"}` | pods equal its ready replicas; one `rollout_info` series |

PromQL goes through Grafana's `/api/datasources/proxy/uid/prometheus/api/v1/query` with the admin
password read from Secret `monitoring/grafana-admin` (redacted), the same transport as the
observability runner; `just query-prometheus` is the manual equivalent. Denial events are those
Gatekeeper emits into the involved namespace (`emitAdmissionEvents`), filtered by time so a denial
from an earlier attempt cannot fail a later healthy run.

The `golden-path` layer (workstation, read-only) checks `golden-path.repo-owned` (generated from the
template; topics `oss-platform-app` and `team-payments`; `catalog-info.yaml` owner
`group:default/payments`; a `*` rule in `CODEOWNERS`), `golden-path.ci-green` (latest `CI.yml` run on
the default branch and its `Security / Result` job succeeded), `golden-path.image-published` (a tag
equal to the head commit), `golden-path.registered` (namespace `team-payments`, type
`deployment/rollout-service`, port 8080, the three identity settings), `golden-path.development-current`
(development binding Ready on the image of the latest green `CI.yml` run on the default
branch, as the spec requires; a red head publishes no image), `golden-path.promoted` (staging and production
bindings exist; production equals the release in `releases/`), `golden-path.owner-consistent`
(repository, Component annotation and `osp` row agree), `golden-path.teams-consistent` (`osp team
list --format json` equals the `team-*` namespaces OpenChoreo lists) and
`golden-path.portal-shows-app` (catalogue entity owner; MANUAL unless spike S8 automates it).

The `docs` layer runs the same functions as `check-capstone`: `docs.matrix-current`,
`docs.demo-script-consistent`, `docs.retrospective-evidence`, `docs.masterplan-current`,
`docs.adr-present`.

## Golden-path run

`just run-golden-path [--confirm=yes] [--relay=yes]` on the workstation. Rows use the layer id
`golden-path-run`; every stage prints its duration, and the summary prints "create to development",
"create to production" and "release commit to canary".

| # | stage | where | how | passes when | timeout |
|---|---|---|---|---|---|
| 0 | `preflight` | ws | `osp doctor` with the automation token; owner token scopes (`repo`, `workflow`; `read:packages` with `--relay=yes`); ssh batch reachability; tunnels `openchoreo` and `apps` answer; automation login (D7); `OSP_COMPONENT_TYPE` unset or `deployment/rollout-service`; one read call for the repository, and if it is missing without `--confirm=yes`, exit 2 | all ok | 120 s |
| 1 | `create` | ws | `osp app create osp-smoke-api --team payments --description … --format json` (bootstrap, CI, `package`, Workload, development wait) | exit 0, or failed step `package` (stage 2 decides) | 2400 s |
| 2 | `image` | ws → server | anonymous token and manifest `HEAD` from the server; if private: remedies, or the relay and an `osp` re-run (D9) | pullable, or imported and `osp` exit 0 | 900 s |
| 3 | `ci-green` | ws | `CI.yml` run for the head commit and its jobs | success, including `Security / Result` and `Publish` | 60 s |
| 4 | `registered` | ws | Component and Workload read from the API with the token | `team-payments`, `deployment/rollout-service`, port 8080, owner annotation `group:default/team-payments`, the three identity settings; otherwise print what was found and the remedy | 60 s |
| 5 | `development` | ws | `osp-smoke-api-development` Ready on the `<sha>` image; through the `apps` tunnel (`127.0.0.1:19080` with the host header): `/health` 200 with `buildSha` = `<sha>`, protected route 401 without and 200 with the token | all | 600 s |
| 6 | `policy-data` | ws → server | `just record-policy-data <image> <sha>` (D8) | data in both files, `apply-policies` ok, admission dry run admitted | 600 s |
| 7 | `staging` | ws | `occ component deploy osp-smoke-api -n team-payments -p payments --to staging` | `osp-smoke-api-staging` Ready on the development release | 600 s |
| 8 | `production` | ws → server | fresh: `just release-canary osp-smoke-api <staging release> team-payments`; existing production: `promote-rollout` a paused canary, or `apply-release` the recorded one | Rollout Healthy 4/4 | 900 s |
| 9 | `release-commit` | ws | bump `.project-version` by one patch (contents API, or pull request per S9) | new commit `<sha2>` on the default branch | 300 s |
| 10 | `create-2` | ws | re-run `osp app create osp-smoke-api --team payments --format json` | as 1 | 2400 s |
| 11–14 | `image-2`, `development-2`, `policy-data-2`, `staging-2` | as 2, 5, 6, 7 | with `<sha2>` | as 2, 5, 6, 7 | as 2, 5, 6, 7 |
| 15 | `production-canary` | ws → server | `just release-canary osp-smoke-api <staging release> team-payments` | paused at step 1 with 1 canary and 3 stable pods Ready, background AnalysisRun Running, no denial event newer than the canary ReplicaSet, `just list-violations` totals 0 | 900 s |

The run stops at the first failing stage, prints its evidence (CI run URL, `osp.failed` record,
denial message, binding condition) and exits 1. When `osp` fails at its development wait, the run
also runs the `registered` assertions before exiting, so a wrong component type or port, or a
missing identity setting (the usual cause of a crash-looping template pod), is named with its
remedy rather than left as a timeout. When production already runs the head commit,
stages 1 to 8 are verified and skipped, so a re-run costs one release.

When spike S11 recorded an identity fallback, the stages above also apply it, as D15 lists:
`OSP_APP_OIDC_JWKS_URL` on the `osp` calls in stages 1, 2, 10 and 11, and the `OIDC_AUDIENCE`
override in stages 5, 7, 8, 12, 14 and 15.

## Capstone drill

`just drill-capstone` (`server` group). Rows use the layer id `drill`. It normally starts from the
golden path's end state: production paused at step 1 with the recorded release (release 2) as canary
and release 1 as stable.

1. `drill.pause-at-first-step`: if production is not paused at step 1, bind the previous release of
   the component; wait for Paused at step 1.
2. `drill.split-measured`: 200 `/health` requests, each on a new connection, counted by
   `metadata.buildSha`. Passes when the canary share is between 10% and 40%.
3. `drill.promote-completes`: `promote-rollout`; Healthy within 300 s with every ready pod on the
   canary's hash.
4. `drill.abort-returns-to-stable`: bind the previous release (a canary), `abort-rollout` while
   paused, 40 `/health` requests all from the stable release, bind the recorded release again,
   Healthy with no new canary.
5. `drill.auto-abort-on-errors`: add `FAULT_EVERY=2` as a production binding override, run the
   authenticated load loop, wait up to 300 s for the canary's AnalysisRun to fail and the Rollout to
   abort with no abort command issued; record the time from canary start to abort; remove the
   override; Healthy on the stable hash with no new canary.
6. `drill.reset-healthy`: production Healthy on the release recorded in `releases/`, overrides equal
   to the snapshot, `releases/` unchanged.

The `finally` restore is described in D10. Its decision table (aborted, paused with the recorded
release as canary, paused with another release as canary, Healthy) is unit-tested, including "fails at
step 2, ends Healthy on the recorded release".

## Recipes

```just
# Prove every verify layer: one PASS/FAIL table, a rubric summary and a redacted report
[group('capstone')]
[positional-arguments]
verify *layers:
    python3 scripts/capstone-demo/capstone.py verify "$@"

# Run the server-side verify layers and print their rows as JSON (called by verify)
[group('server')]
[positional-arguments]
verify-layers *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Golden path on the demo app, from osp app create to a production canary
[group('capstone')]
[arg("confirm", long="confirm", pattern="yes|no")]
[arg("relay", long="relay", pattern="yes|no")]
run-golden-path confirm="no" relay="no":
    python3 scripts/capstone-demo/capstone.py golden-path --confirm={{ confirm }} --relay={{ relay }}

# Canary drill on the demo app: split, promote, abort, automatic abort; ends Healthy
[group('server')]
[positional-arguments]
drill-capstone *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Platform verify, golden path, team lifecycle, drill and full verify into one report
[group('capstone')]
[arg("rebuild", long="rebuild", pattern="yes|no")]
[arg("confirm", long="confirm", pattern="yes|no")]
prove-capstone rebuild="no" confirm="no":
    python3 scripts/capstone-demo/capstone.py prove --rebuild={{ rebuild }} --confirm={{ confirm }}
```

Also, in group `capstone`: `record-policy-data image sha`, `record-evidence`, `prepare-demo`,
`run-demo *step` and `render-capstone`; in group `server` (same shape as above, each with
`scripts/<recipe>.sh` and its bats test): `verify-image-admission`, `import-image` and
`run-demo-step`; in group `check`: `check-capstone`, which joins `just check`. The `capstone` group
runs on the workstation; `verify`, `render-capstone` and `check-capstone` also run anywhere.
Environment flags are not used for these options, because delegation drops workstation variables.

## Documents

- `docs/capstone.md`: a 60-second architecture pitch (planes, golden path, one command that proves
  it), how to read the map, the generated capstone map, and links to the latest evidence, the demo
  script, the retrospective and the masterplan. Catalogue groups and required ids:
  - README requirements (`RQ-api`, `RQ-policy`, `RQ-app`), checklist (`CL-rollouts`, `CL-image`,
    `CL-deploy`, `CL-production`, `CL-verify`, `CL-bonus`) and optional items (`OPT-auth`,
    `OPT-tenancy`, `OPT-scanner`, `OPT-dashboard`);
  - pre-flight items (`PF-cluster`, `PF-policy`, `PF-api`, `PF-dns`, `PF-idp`, `PF-origins`);
  - Minimum Viable Capstone (`MVC-api`, `MVC-policy`, `MVC-rollout`, `MVC-verify`);
  - requirement areas (`AREA-1`, `AREA-2`, `AREA-3`, `AREA-4`,
    `AREA-5`, `AREA-6`);
  - rubric lines (`RUB-T1` 15, `RUB-T2` 10, `RUB-T3` 10,
    `RUB-T4` 10, `RUB-T5` 5, `RUB-I1` 15, `RUB-I2` 10,
    `RUB-I3` 5, `RUB-U1` 10 (manual), `RUB-U2` 10 (manual));
  - success checklist (`M8-1` … `M8-9`), the M2 and M3 guardrails (`GRD-1` … `GRD-4`), expected
    outputs (`OUT-vulnerable`, `OUT-falco`, `OUT-api`, `OUT-cli`, `OUT-automation`, `OUT-ui`),
    module rows (`MOD-M1` … `MOD-M8`) and closed gaps (`GAP-1` Rollout kinds, `GAP-2` automatic
    rollback, `GAP-3` JWT, `GAP-4` reconciliation, `GAP-5` platform components pass the guardrails).
  - The `AREA-*`, `M8-*`, `GRD-*`, `GAP-*` and `RUB-*` ids are the stable ids that
    `bootstrap-repository` seeded in `docs/capstone.md`; the other groups are new here.

  The team lifecycle rows prove `AREA-4`, `OUT-automation`, `RUB-T4` and
  `GAP-4` (`team-lifecycle.team-appears-30s`, `team-lifecycle.team-disappears-30s`,
  `team-lifecycle.drift-repaired`).
  Course vocabulary maps to this platform as: Teams API → OpenChoreo API and `osp`; teams operator →
  OpenChoreo controllers and the teams controller; team UI → OpenChoreo portal; Keycloak → ThunderID;
  local registry → GHCR. The one deliberate deviation is team creation: the course creates a team in
  its UI; here a team is a reviewed change to `teams/<name>.yaml` published with `just apply-teams`,
  which the controller reconciles, and `osp team list`, the OpenChoreo API and the portal show the
  result. `OUT-cli`, `OUT-ui`, `AREA-5` and `AREA-6` map to
  `team-lifecycle.team-appears-30s`, `team-lifecycle.team-disappears-30s`, `golden-path.teams-consistent`,
  `golden-path.portal-shows-app` and the golden path's `create` stage, and the map says so in their
  rows.
- `docs/demo-script.md`: one row per step: overview 30 s, verify 30 s, denials 55 s, falco 45 s,
  teams 45 s, golden-path 60 s, canary 60 s, promote 65 s, abort 50 s, auto-abort 130 s, wrap-up 30 s
  (600 s). Each row gives the command, what to point at (terminal, portal, Argo Rollouts dashboard,
  Grafana) and the fallback (the matching rows of `docs/evidence/capstone-proof.md`, or a named
  recipe). The auto-abort row starts the faulty canary first and narrates Grafana's
  pods-by-ReplicaSet panel while the analysis runs. The T-30 checklist is `just prepare-demo`, then
  `just open-tunnels` for the portal, Grafana and Rollouts dashboard, then the browser tabs. Q&A
  follows the ten minutes.
- `docs/retrospective.md`: Went well, Would change, Next steps, Capstone questions (the six
  discussion questions answered for this platform) and Known limitations. Every bullet in the first
  two sections ends with a link to a check id, file, ADR or pull request. Next steps include at least
  GitOps (OpenChoreo with Flux CD, promotion by pull request), admission data from scanner output
  (signed scan and coverage attestations checked at admission, keyed by digest, replacing the static
  maps and the D8 feed) and the OpenChoreo build plane (source-to-image in the workflow plane,
  replacing the GitHub-build and GHCR-pull split). Known limitations include the hand-copied, per-release CVE
  entries (D8), the replica-count traffic split, and the admin-bound automation client used for
  app traffic.
  `check-capstone` fails when one of those three next steps or one of the six questions is missing.

## Masterplan as built

- Every page title gets "As built <YYYY-MM-DD>".
- Page 1 (golden path): the real demo names (`osp-smoke-api`, team `payments`), each step tagged with
  its proving check id, and the measured stage times from the final evidence (task 9.2 refreshes
  them).
- Page 2 (platform by plane): each component with its version from `versions.env`, real namespaces
  and ports (8180, 19080, Grafana 3000, Rollouts dashboard 3100), production as "Deployment
  `replicas: 0` + Rollout `workloadRef`", one Prometheus from the OpenChoreo metrics module, and every
  recorded deviation; anything not built is greyed with "planned".
- Page 3 (roadmap): each change coloured by final status (merged and archived, with its pull request
  number; parked, with the reason; not started) and the legend updated.
- Page 4 (new, id `capstone-proof`): `verify` → registry → workstation layers, then one hop to the
  server layers → table, rubric and evidence; `prove-capstone`'s phases; the golden-path stages; the
  drill (pause, promote, abort, automatic abort, reset).

## Contracts consumed

| need | provider | name used here |
|---|---|---|
| delegation, versions, tool install, checks, docs | bootstrap-repository | `server` group shape, `run_here`, `scripts/on-server.sh`, `check-justfile.sh`, `versions.env`, `tools/` uv project, `check`, `check-tests` discovery, `export-diagrams` (1-based `--page-index`, `<base>-<slug>.png`), `.project-version`, `scripts/next-version.sh`, `docs/capstone.md` (seeded IDs, extended in place), `scripts/lib/report.sh` with `VERIFY_ROWS` rows (foundation), README and `AGENTS.md` pointers |
| kubeconfig, ports, tunnels, teardown | add-platform-foundation | kubeconfig path above, `ports.tsv` rows `openchoreo` 8180, `apps` 19080, `grafana` 3000→30030, `rollouts` 3100→30031, `open-tunnels`, `verify-foundation` ids, `verify-tunnels`, `deploy-probe`, `delete-probe`, `delete-cluster`, `run-kubectl`, `scripts/lib/report.sh` |
| OpenChoreo API, portal, ThunderID, `occ` | add-openchoreo-core | API `http://api.openchoreo.localhost:8180`, application URL pattern above, issuer, token and key-set URLs, the `oss-platform-automation` client and its secret in `oss-platform-system`, `login-occ`, `verify-openchoreo` ids, the platform bring-up recipe `create-platform` |
| policy data, constraints, ids | add-policy-guardrails | `policies/vulnerability-scan/constraint.yaml` (`vulnerabilityData`, key = `without_digest()`, the exact reference), `policies/code-coverage/constraint.yaml` (`coverageData`, key = 40-hex SHA), `apply-policies`, `check-policies`, `list-violations`, `verify-policies` ids, `verify-policies --require-rollouts` |
| Falco test and demo | add-runtime-security | `verify-runtime-security` ids, `show-alerts`, `start-falco-demo` (needs a TTY), `falco-test` |
| Prometheus, Grafana, PromQL | add-observability | Prometheus URL above, data source uid `prometheus`, Secret `monitoring/grafana-admin`, `verify-promql` sets and check names, `query-prometheus` |
| Rollout, analysis, releases | add-progressive-delivery | `deployment/rollout-service`, `success-rate`, `releases/<ns>/<c>/`, `release-canary c r [ns]`, `apply-release c [ns]`, `apply-releases`, `promote-rollout c [ns]`, `abort-rollout c [ns]`, `get-rollout c [ns]`, `apply-drill`, `import-rollout-probe` (fallback F-B only), `drill-canary` (probe only), `open-rollouts`, dashboard API on server `127.0.0.1:3100` |
| teams | add-team-tenancy | `teams/*.yaml`, `team-<name>`, project `<name>`, portal owner `group:default/team-<name>`, `verify-teams`, `test-team-tenancy`, `seed-teams`, `apply-teams`, the controller's managed-by label |
| app lifecycle | add-osp-cli | `osp app create … --format json` and its steps (`package`, `OSP_PULL_CHECK`), `osp.failed`, `OSP_OPENCHOREO_TOKEN`, `OSP_COMPONENT_TYPE`, `OSP_APP_OIDC_JWKS_URL` (`osp` appends `OIDC_ISSUER` and `OIDC_JWKS_URL` only when `workload.yaml` lacks them), `osp app list` and `osp team list` JSON shapes, `osp doctor --format json`, `install-desk-tools`, `osp-smoke-api` |
| demo app behaviour | fastapi-app-template | port 8080, `/health` `version` and `metadata.buildSha`, `/greetings/{name}` (authenticated), OpenAPI `security`, `.project-version`, `FAULT_EVERY` inside auth, `http_requests_total{method,route,status}`, `CI.yml` jobs and the `test-reports` artefact, image tags, `workload.yaml` descriptor checks: `OIDC_AUDIENCE` equals the app name, no URL or host and port, each variable once |
| scan document | oss-security-workflows | normalised findings `oss-security-workflows/findings/v1` (`counts.critical`, `counts.high`), container gate `CRITICAL\|fixed`, artefact names `<tool>.scan[.<slug>].json` |

The siblings now agree on the Rollouts dashboard NodePort (30031 behind server port 3100, the
foundation's `rollouts` row) and on the `success-rate` provider address
(`openchoreo-observability-prometheus` on 9091, the only Prometheus). `capstone.analysis-wiring`
and `capstone.dashboard-lists-rollout` still fail loudly if either drifts.

## Spikes (task group 1)

| id | question | fallback |
|---|---|---|
| S1 | Do the archived specs match the contracts table (recipe names, arguments, ports, row ids, osp defaults and `osp.failed` shape, the secret key of the automation client, the bring-up recipe)? | Use the archived names; add a thin wrapper here only where a contract is missing, and record it in the ADR. |
| S2 | Does every `verify-<layer>` print through a helper that can emit rows, and which ids does it print? | Register that layer as `exit` and open an issue for it to adopt the helper. |
| S3 | Is the demo app's GHCR package anonymously pullable after its first CI run? | The owner makes it public once by hand, or `--relay=yes` (D9). |
| S4 | Can the drill bind another existing release in production; does OpenChoreo leave promote and abort alone on its next reconcile; and does adding then removing a `FAULT_EVERY` binding override return the template to the stable hash with no new canary? | Patch `spec.releaseName` of `osp-smoke-api-production` with kubectl, as the probe drill does; if removing an override starts a new canary, the drill re-binds the recorded release and promotes fully; if OpenChoreo reverts Rollout status, the drill fails loudly and the gap goes to the retrospective. |
| S5 | With an authenticated request, does `FAULT_EVERY=2` produce 500 on every second request, and do the `http_requests_total` series carry `status` and `rollouts_pod_template_hash`? | Set `analysis.requestsMetric` and the error filter for the component; failing that, mark `drill.auto-abort-on-errors` FAIL with the reason, keep the probe drill as the automatic-abort proof, and open an issue on the template. |
| S6 | Which artefacts of `CI.yml` hold the container scan's normalised findings and `coverage.json`, and do their counts match the security workflow's summary? | grype, pinned by digest, on the workstation against the image with the same counting rule; coverage from the `Validate` job summary. |
| S7 | Does `/health` report `metadata.buildSha` through the gateway, and is `.project-version` the only version source the release commit must change? | Replica split from the Rollout status; the release commit edits the file the template documents. |
| S8 | Can the portal catalogue API be read with a token from the documented login flow? | Keep `golden-path.portal-shows-app` MANUAL and put the browser check in the prep list. |
| S9 | Does a contents-API commit pass the demo repository's ruleset? | Open a pull request and squash-merge it once its checks pass. |
| S11 | Identity (D15): the token's `iss` and `aud`, JWKS reachability from a development pod, and 200/401/401 for token, none and forged. | The D15 fallbacks: `OSP_APP_OIDC_JWKS_URL` from `verify/capstone.toml`, and an `OIDC_AUDIENCE` release binding override; never a `workload.yaml` edit (issue #8). If JWKS stays unreachable, record the gap and report the auth checks and the automatic abort as FAIL with the reason. |

S10 of the earlier draft (field-manager survival) is gone, because D8 no longer writes into the live
constraints outside `apply-policies`.

## Versions

No new pins in `versions.env` unless the S6 fallback is taken (grype by digest). ruff and mypy are
pinned in `tools/pyproject.toml` and locked in `tools/uv.lock`, the documented exception for check
tooling. The scripts read `versions.env` (`OPENCHOREO_VERSION` 1.3.3, `ARGO_ROLLOUTS_VERSION`
v1.10.2, `GATEKEEPER_VERSION` v3.23.1 as set by the earlier changes; each was the latest stable
release on GitHub on 2026-12-01, with only release candidates newer). Runtime needs: Python 3.12 or
newer, `gh` 2.40 or newer, docker and draw.io Desktop on the workstation, openssl on the server. The
`[arg(… long=…, pattern=…)]` attribute was tried with just 1.56.0; task 2.1 checks the README's
stated floor (1.53) and raises it if that version lacks the attribute.

## Risks / Trade-offs

- [The golden path takes 30–45 minutes, mostly CI] → `verify` never waits for CI and reads the
  latest proof instead; the golden path skips stages already true and records each stage's time.
- [A sibling layer renames a check id] → declared checks must report, so the run fails with
  `not reported` and names the id; the catalogue test fails in `just check` as well.
- [The lab policy feed looks like a bypass] → it only records the app's own scan and coverage
  output through the guardrails' reviewed data files, never lowers thresholds, and is named as a lab
  shortcut in the retrospective.
- [One CVE entry per repository governs every tag, including a rollback target] → stated in D8 and
  the retrospective; the real fix is digest-keyed attestations.
- [Creating a public repository is a side effect outside this repository] → the owner's explicit
  go-ahead (D17), `--confirm=yes`, a fixed name, reuse on re-runs, no deletion, only the
  workstation's login, and a park path when there is no go-ahead.
- [Drill traffic uses the admin-bound automation client] → the token never leaves the server, goes
  only to the demo app on loopback, is redacted, and expires in an hour; a least-privilege client is a
  next step in the retrospective.
- [A drill leaves production half-released] → the `finally` restore with `retry` and `promote
  --full`, `prepare-demo`'s reset, and an exit code that reflects the restore.
- [Splits follow replica counts, not exact weights] → said in the demo and the retrospective; the
  check accepts 10–40% at the 25% step, as the progressive-delivery spec does.
- [Every plane running at once strains the server] → one layer and one canary at a time; the
  evidence records peak memory from the observability footprint check.
- [A rebuild invalidates tokens and client secrets] → the rebuild path logs in again with the new
  automation secret before any stage that needs the API.
- [An identity fallback edits the demo repository's `workload.yaml`] → the template's descriptor
  checks reject it, `Validate` and `Publish` fail and the golden path stalls; D15's fallbacks use
  `OSP_APP_OIDC_JWKS_URL` and release binding overrides instead, and a unit test fails if any stage
  writes `workload.yaml` (issue #8).

## Migration Plan

Additive. `just verify` keeps its name; any earlier body moves into `verify/layers.toml`.
`docs/capstone.md` keeps its seeded rows and IDs; the generated matrix replaces the hand-kept table
between its markers (the link and capstone checks in `check-lint` catch stale references).
The demo app's policy data and release record are committed together by the owner. After the final
proof passes, `.project-version` moves to `1`. Rollback: revert the change; the layer recipes are
untouched, and the demo repository on GitHub can stay as a showcase.

## As built: spike outcomes and deviations (2026-12-02)

Recorded while implementing; where a spike disproved an assumption, the fallback above was taken
and this section says so. The owning change wins where changes disagree.

- **Demo app (task 1.4, D17).** The owner chose to reuse `u-ways/osp-smoke-api` (team `payments`),
  so no other public repository exists; `verify/capstone.toml` names it, and every `capstone-api`
  above now reads `osp-smoke-api`. Its GHCR package was public before the first run (S3: the
  anonymous token and the manifest `HEAD` answer 200), so the relay was not needed.
- **Layout (S1, D4).** The Python lives in `scripts/capstone-demo/` and its tests in
  `tests/capstone-demo/`, as `repository-workflow`'s contract for later changes and `AGENTS.md`
  require, not in `tools/capstone/`.
- **Check ids (S2).** The registry uses the ids each layer printed on the live server, which differ
  from the draft for the foundation (`hairpin-dns`), the guardrails (`gatekeeper-ready`,
  `policies-enforced`, `webhooks-fail-open`, `scope-cells-labelled`, `scope-ignore-label`,
  `deny-replicaset-in-production`, `deny-bare-pod-in-production`, `deny-cell-label-override`,
  `denial-event`, `denial-logged`, `scope-config-safety-net`), runtime security
  (`system-namespaces-covered`, `no-shell-alert-without-tty`, `sidekick-isolated`), observability
  (`adapter`, `objects-and-exposure`, `guardrail-fit`, `guardrail-audit`) and the team lifecycle
  (`cleanup`). `verify-promql` writes no rows, so `promql-production` and `promql-rollouts` are
  `exit` layers whose declared checks inherit the exit status.
- **`verify-openchoreo defaults` (owning layer: platform-core).** It failed because the
  `rollout-service` type of `add-progressive-delivery` sets `allowedWorkflows: []`. An empty list
  allows no workflow, so the check now names only types whose list is non-empty (smallest change, in
  `scripts/openchoreo/verify-openchoreo.sh`, with a bats test).
- **Runtime-security parity test (owning layer: runtime-security).**
  `test_lines_and_rows_match_report_sh` compared rows including `report.sh`'s whole-second timings,
  so it failed when a check straddled a second boundary; it now compares the rows without `seconds`.
- **Identity (S11, D15).** ThunderID issues client-credentials tokens with `aud` equal to the client
  id (`oss-platform-automation`) and refuses another audience unless a resource server is
  registered for it. The audience fallback is therefore taken: `oidc_audience =
  "oss-platform-automation"`, set as an `OIDC_AUDIENCE` override on the development and staging
  bindings and in `releases/team-payments/osp-smoke-api/production.yaml`; the Workload keeps
  `OIDC_AUDIENCE=osp-smoke-api`. The key set answers through the hairpin, so `oidc_jwks_url` stays
  empty: a development pod answers 401 without a token and 200 with one.
- **Scan counts (S6, D8).** The scan document is the security workflow's unzipped artefact
  `grype-image.scan.json`, which `gh run download` cannot unpack, so the artefact endpoint of the API
  is read instead; coverage comes from `test-reports/coverage.json`. The demo image carries 18 high
  findings in Debian base packages with no fix released, which would deny every release, so the
  counting rule became: every non-excluded critical finding, and every non-excluded high finding
  that has a fix (stricter than the workflow's own `CRITICAL|fixed` gate). Data keys are written
  double-quoted, so a commit that looks numeric stays a string.
- **Release commit (S7, S9).** `.project-version` is not the only version source: the template's
  `check-openapi` compares `docs/api/openapi.json`'s `info.version`, so the release commit changes
  both files in one GraphQL `createCommitOnBranch` commit (signed by GitHub). The first attempt
  changed only `.project-version` (demo commit `10efe32`), and its CI failed `Validate`; that head
  stays red until a commit re-exports the OpenAPI document (see the pull request).
- **Drill canaries (S4, S5, D10).** A canary binds an older release with another image when one
  exists; with a single release (the state left by the red second release) it is the recorded
  release with `FAULT_EVERY=1000000`, which faults nothing in practice but makes `/health` report
  WARN, so the split and the abort are counted by `/health` status instead of `buildSha`. Measured
  live: 47 of 200 answers on the canary (24%), promote to Healthy in 98 s, abort with 40/40 answers
  stable, and the analysis aborted a `FAULT_EVERY=2` canary 88 s after it started (load: 767
  answers 200, 108 answers 500). Re-applying the record always returned Healthy with no new canary.
- **Secret-scan allowlist for commit-tagged images.** The release snapshot's image line and the
  exact scan-data key (D8) are `ghcr.io/u-ways/osp-smoke-api:<40-hex commit>`; the app name ends in
  `api`, so gitleaks' `generic-api-key` reads the commit as a key. Neither can be reworded (the
  snapshot is exported, the key is what the policy looks up), so `.gitleaks.toml` extends the
  default rules (all stay on) with two allowlists of that one rule, each scoped to one path and to a
  line that is exactly such an image: `releases/<ns>/<component>/<release>.yaml` image lines and
  `policies/vulnerability-scan/constraint.yaml` keys. This is the narrow allowlist
  `bootstrap-repository`'s design names for such values; checked with the pinned gitleaks 8.30.1 on
  the tree and the history, and against planted keys on the same lines and paths, which it still
  reports. The release record is committed with the policy data.
- **Portal (S8).** The catalogue API needs the portal's browser sign-in, so
  `golden-path.portal-shows-app` stays MANUAL.

## Open Questions

- Whether to keep `osp-smoke-api` public as a showcase after the course or archive it by hand.
  No check or task depends on the answer.
