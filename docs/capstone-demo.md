# Capstone demo: operator guide

Use `just verify` to check the platform and `just prove-capstone` to exercise the golden
path, teams controller and canary drill. The [two client rehearsals](demo-script.md#team-walkthrough)
exercise the portal and CLI separately. Each requires permission for the named lab
under [ADR 017](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md).

See [ADR 016](adr/016-prove-the-platform-with-verify-and-prove.md) for the proof design,
the [capstone map](capstone.md) for the checks and the [demo script](demo-script.md)
for the ten-minute presentation.

The code lives in [`scripts/capstone-demo/`](../scripts/capstone-demo/) (standard-library Python
behind thin shell wrappers), its settings in [`verify/`](../verify/): the layer registry
`layers.toml`, the proof catalogue `catalogue.toml` and the demo settings `capstone.toml`.

## Verify

```sh
just verify                                    # every verify layer
just verify policy-guardrails progressive-delivery   # only those layers
```

`just verify` runs every verify layer of [`verify/layers.toml`](../verify/layers.toml), one at a
time, and prints one table with a status per check, the capstone rubric, one `RESULT` line and the
report path. This example predates the client rehearsals.

```text
RESULT: PASS  15 layers, 214 checks: 205 pass, 0 fail, 6 skip, 3 manual (6m40s)
report: .evidence/capstone/20261202T150000Z-verify/report.md
```

**Where layers run.** Each layer names its host. From the workstation, `just verify` first runs the
workstation layers (the tunnels, `osp doctor`, the golden-path state) and the `any` layers, then
every server layer in one delegated call, `just verify-layers <ids>`, bounded by the sum of their
timeouts and grace periods plus 180 s. Without ids, `just verify-layers` runs the server's verify
layers only; a proof phase (`team-lifecycle`, `drill`) runs only when it is named. The server
prints its rows as JSON between the lines `--- capstone-rows begin ---` and
`--- capstone-rows end ---`, so nothing else the delegation prints can break the merge. Run on the server, `just verify` shows workstation layers as
`SKIP (workstation only)` and says the run is partial.

**Statuses.** PASS; FAIL (the run exits 1); WARN (never fails the run); SKIP, allowed only for the
ids a layer lists in `may_skip` (any other SKIP of a declared check is a FAIL); MANUAL, allowed
only for the ids in `manual`. A declared check that a layer does not report is `FAIL (not
reported)`; a layer that exceeds its timeout gets SIGTERM, its grace period for its traps (20 s,
or the registry's `grace`: 1200 s for the drill's restore, 600 s for the team proof's clean-up),
then SIGKILL, and its unreported checks are `FAIL (timeout after Ns)`. Rows a layer reports but does not declare,
such as the guardrails' `example:<policy>/<file>` rows, are shown and counted.

**Exit codes.** 0 no check failed; 1 at least one failed; 2 a usage or registry error (an unknown
layer id, a duplicate id, invalid TOML), before any check runs; 130 after clean-up on Ctrl+C.

**Reports.** Every run writes `.evidence/capstone/<UTC timestamp>-verify/report.json` (one record
per check: layer, check, status, seconds, detail) and `report.md` (the printed table), and points
`.evidence/capstone/latest` at them. Details are redacted: bearer tokens, GitHub tokens, JWTs and
every value read from a Secret become `[REDACTED]`, the home directory `~`, the user name `<user>`
and the server's host name `<server>`; each detail is cut to 400 characters. `.evidence/` is
ignored by git and kept on the server across syncs.

**Residue.** Each layer declares the throwaway objects it may leave behind (`namespace:falco-test`,
`namespace-prefix:guardrails-test-`, `namespace-label:oss-platform.dev/verify=…`, or
`recipe:delete-probe`). The runner deletes what they match before and after the layer, and reports
one `runner.no-residue` row at the end.

**Rubric.** Each rubric line of the catalogue maps to check ids: PASS when every one passed, FAIL
when any failed, NOT PROVEN when any was skipped, manual or not run (the end-to-end line then names
`just prove-capstone`). The two understanding lines are presenter-judged and show MANUAL with the
status of their supporting document checks.

### Layers

| Layer | Host | Command | What it proves |
| --- | --- | --- | --- |
| `platform-foundation` | server | `just verify-foundation` | Host, k3d cluster, loopback ports, hairpin, GHCR pulls |
| `access` | workstation | `just verify-tunnels` | The probe answers through a workstation tunnel |
| `platform-core` | server | `just verify-openchoreo` | OpenChoreo planes, defaults, credentials, identity, portal, API, occ, MCP |
| `team-tenancy` | server | `just verify-teams` | Teams in sync, cells, quotas, network policies, access, guards |
| `policy-guardrails` | server | `just verify-policies --require-rollouts` | Every policy example and named denial, scope and audit |
| `runtime-security` | server | `just verify-runtime-security` | Falco detects a root shell, stays quiet otherwise |
| `observability` | server | `just verify-observability` | Prometheus, Grafana, dashboards, PromQL |
| `promql-production` | server | `just verify-promql production` | Production pods and Rollouts in Prometheus (exit layer) |
| `promql-rollouts` | server | `just verify-promql rollouts` | Argo Rollouts metrics and `rollout_info` (exit layer) |
| `progressive-delivery` | server | `just verify-progressive-delivery` | Argo Rollouts, the component type, analysis and dashboard |
| `osp-cli` | workstation | `osp doctor --format json` | The developer CLI's prerequisites (exit layer) |
| `capstone` | server | `capstone.py checks capstone` | The demo app in production and the cross-layer wiring (below) |
| `golden-path` | workstation | `capstone.py checks golden-path` | The demo app's state across GitHub, OpenChoreo and `osp` (below) |
| `docs` | any | `capstone.py checks docs` | The capstone documents match the code |
| `evidence` | any | `capstone.py checks evidence` | The latest proof and local portal and CLI reports, plus a manual browser check |

### Adding a layer

Give the layer's recipe the shared report helper (`scripts/lib/report.sh`, or a runner writing the
same v1 rows to `VERIFY_ROWS`), then add a `[[layer]]` to `verify/layers.toml` with its id, mode,
host, command, kind, declared checks, residue and timeout, run `just verify <id>` once, and map its
checks in `verify/catalogue.toml` (`just render-capstone` regenerates the map). A layer that writes
no rows is registered with `kind = "exit"`.

### The `capstone` layer (server)

| Check | What it proves |
| --- | --- |
| `capstone.platform-pods-ready` | Every pod in the platform namespaces of `verify/capstone.toml` is Ready or Succeeded, none in CrashLoopBackOff or ImagePullBackOff |
| `capstone.analysis-wiring` | The `success-rate` analysis queries the only Prometheus (`openchoreo-observability-prometheus` on 9091) and its query returns one sample for the demo app's real arguments (`rollout-drill`'s while the app is absent) |
| `capstone.production-rollout` | The demo app's production Rollout starts its canary with `setWeight: 25` then `pause: {}`, is Healthy or paused at step 1, carries a 40-hex `commit-sha`, references a `replicas: 0` Deployment, and has no Gatekeeper denial newer than its current ReplicaSet |
| `capstone.production-endpoint` | `/health` through the data-plane gateway (host from the production HTTPRoute) answers UP with the `buildSha` of the release recorded in `releases/`; while paused at a canary step, 30 answers come only from the stable and canary builds, the recorded release among them |
| `capstone.rejects-anonymous` | Every route whose OpenAPI entry declares security answers 401 without a token; FAIL when none declares it |
| `capstone.rejects-forged-token` | An RS256 token with the expected issuer and audience, signed with a throwaway openssl key, is refused with 401 |
| `capstone.accepts-platform-token` | A ThunderID client-credentials token is accepted (200) on the sample route |
| `capstone.app-request-series` | The app's production `http_requests_total` series carry `rollouts_pod_template_hash`, which the analysis filters on (a missing series scores as success and never aborts) |
| `capstone.dashboard-lists-rollout` | The Rollouts dashboard API lists the Rollout, strategy Canary, Healthy or Paused |
| `capstone.grafana-shows-rollout` | PromQL through Grafana: the Rollout's running pods equal its ready replicas, and one `rollout_info` series with `strategy="canary"` |
| `capstone.image-tags` | GHCR lists at least two commit tags of the demo app (MANUAL while the package is private) |

While the demo app is not registered, its rows show SKIP with `run just run-golden-path`; the
platform rows always run.

### The `golden-path` layer (workstation)

| Check | What it proves |
| --- | --- |
| `golden-path.repo-owned` | The repository came from the template, carries the topics `oss-platform-app` and `team-payments`, `catalog-info.yaml` names `group:default/payments` and `CODEOWNERS` has a `*` rule |
| `golden-path.ci-green` | The latest `CI.yml` run on the default branch succeeded, including `Security / Result` |
| `golden-path.image-published` | GHCR has a tag equal to the head commit |
| `golden-path.registered` | The Component is in `team-payments`, of type `deployment/rollout-service`, port 8080, with the three identity settings |
| `golden-path.development-current` | The development binding is Ready on the image of the latest green `CI.yml` run on the default branch (the head commit when its CI is green; a red head publishes no image) |
| `golden-path.promoted` | Staging and production bindings exist, and production binds the release recorded in `releases/` |
| `golden-path.owner-consistent` | The owning team is the same in `catalog-info.yaml`, the repository topic, the Component's owner annotation and `osp app list`; a mismatch names each value and where it was read |
| `golden-path.teams-consistent` | `osp team list` equals the team namespaces OpenChoreo holds |
| `golden-path.portal-shows-app` | MANUAL: the portal's catalogue lists the app with owner team-payments (the catalogue API needs a browser sign-in) |

### The `evidence` layer (any)

`evidence.latest-proof` reads the newest proof report (`.evidence/capstone/*-prove/` or, when
newer, the committed `docs/evidence/capstone-proof.json`) and re-reports its `golden-path-run.*`,
`team-lifecycle.*` and `drill.*` rows with the proof's date and commit: PASS while the proof is at
most 14 days old (`[evidence] max_age_days`), SKIP when it is older or absent, and FAIL when the
newest proof failed, naming the failed checks.

The same layer reads the newest local reports from the [two team rehearsals](demo-script.md#team-walkthrough).
Run `just verify evidence` in the rehearsal worktree. It never starts a session or submits a change.

| Check | Evidence |
| --- | --- |
| `evidence.teams-portal` | `just run-demo teams` observes both requests from the paired portal view |
| `evidence.teams-cli` | `just run-demo teams cli` observes both requests from `osp` in a separate session |
| `evidence.teams-browser` | MANUAL. Follow the link from the signed-in portal, compare the table with the API and CLI at each stage, then return |

The first two checks replay the timing, identity, hash and absence checks on each client's
latest `.evidence/capstone/*-teams-<client>/report.json`. A missing or expired report is SKIP
under the same 14-day limit. A failed or incomplete recent run is FAIL. The two recordings
must use the same lab target, separate sessions and different namespace UIDs. Keep both
reports in the same worktree. An overall PASS can include SKIP and MANUAL rows. Inspect
all three rows before claiming the client journey.

## Golden path

```sh
just run-golden-path --confirm=yes     # --relay=yes only if the package must stay private
```

Prerequisites: `just open-tunnels` running, `just install-osp` and `just install-desk-tools`, the
owner's gh login with `repo` and `workflow`, and the owner's go-ahead for the demo repository
(design D17). The demo app is `osp-smoke-api` (team `payments`), the repository `osp`'s own live
checks use, chosen by the owner so that no further public repository exists. Without
`--confirm=yes`, a run that finds no demo repository exits 2 after one read call and changes
nothing on GitHub. The argument is a long option: `just run-golden-path confirm=yes` is rejected.

**Package visibility.** The cluster pulls anonymously. The demo package was already publicly
pullable after its first publish. For a private package, `osp` stops at its `package` step with
the settings URL where it can be made public. The opt-in relay
(`--relay=yes`) pulls the image with a temporary docker login on the workstation, streams it to
the server's Docker and imports it into the cluster; no GitHub credential reaches the server.

**Credentials on the workstation.** The run logs occ in as the admin-bound automation client with
`HOME` set to a run-private folder (`capstone-occ-*` in the temporary directory), and occ keeps the
client's secret and token in plain text in that folder's `.openchoreo/config` while the run lasts;
the relay's temporary docker config (`capstone-docker-*`) holds the owner's GitHub token the same
way. Both are removed when the run ends, also on Ctrl+C, SIGTERM and SIGHUP, and the next preflight
removes any that a killed run left behind.

Every stage is one row of the layer `golden-path-run`, with its duration:

| Stage | What it does | Passes when |
| --- | --- | --- |
| `golden-path-run.preflight` | Removes run-private folders an earlier run left behind; `osp doctor` with the automation token, the gh scopes, ssh, the `openchoreo` and `apps` tunnels, an automation login in a run-private home, `OSP_COMPONENT_TYPE`, and one read of the repository | all hold |
| `golden-path-run.create` | `osp app create osp-smoke-api --team payments --format json`: claim, ownership commit, registration, CI, package, Workload, development | exit 0, or a stop at `package` |
| `golden-path-run.image` | The image of the head commit pulls anonymously (or the relay) | pullable, and `osp` resumed |
| `golden-path-run.ci-green` | The head commit's `CI.yml` run | success, with `Security / Result` and `Publish` |
| `golden-path-run.registered` | Component and Workload, read from OpenChoreo | team namespace, type, port 8080, owner, identity settings |
| `golden-path-run.development` | The audience override (below), then the development binding and its endpoint through the `apps` tunnel | Ready on the head commit; `/health` `buildSha` matches; the sample route 401 without and 200 with a token |
| `golden-path-run.policy-data` | `just record-policy-data <image> <sha>` | data in both constraint files, `apply-policies` ok, a production dry run admitted |
| `golden-path-run.staging` | `occ component deploy osp-smoke-api -n team-payments -p payments --to staging`, then the override | staging Ready on the development release |
| `golden-path-run.production` | `just release-canary osp-smoke-api <release> team-payments` | Rollout Healthy 4/4 |
| `golden-path-run.release-commit` | `.project-version` and `docs/api/openapi.json` bumped by one patch in one GraphQL `createCommitOnBranch` commit, signed by GitHub (a pull request squash-merged once its checks pass if the branch refuses it, spike S9) | a new commit on main |
| `golden-path-run.create-2` | `osp app create` again: CI, image and development follow the new commit | exit 0 |
| `golden-path-run.image-2` | As `image`, for the new commit | pullable |
| `golden-path-run.development-2` | As `development`, for the new commit | as `development` |
| `golden-path-run.policy-data-2` | As `policy-data`, for the new image | admitted |
| `golden-path-run.staging-2` | As `staging`, for the new release | Ready |
| `golden-path-run.production-canary` | `just release-canary` with the second release | paused at step 1, 1 canary and 3 stable pods Ready, background AnalysisRun Running, no denial, zero audit violations |

The run stops at the first failing stage and prints its evidence (the CI run URL, `osp`'s failure
record, the denial message, the binding's condition). When production already runs the head
commit, stages 1 to 8 are verified and skipped, so a re-run costs one release. It ends by printing
three durations: create to development, create to production, and release commit to canary.

**Identity (design D15).** ThunderID issues client-credentials tokens whose audience is the client
id, `oss-platform-automation`, and refuses another audience unless a resource server is registered
for it. The Workload keeps `OIDC_AUDIENCE=osp-smoke-api` from the demo repository's
`workload.yaml`, which is never edited; the golden path sets `OIDC_AUDIENCE` as a
`workloadOverrides` env entry on the development and staging bindings and in
`releases/team-payments/osp-smoke-api/production.yaml`, so production keeps it through every
release, the drill and its restore.

**Lab policy data (design D8).** `just record-policy-data` reads the release's own CI artefacts
(`grype-image.scan.json`, the security workflow's normalised findings, and
`test-reports/coverage.json`), counts every critical finding and every high finding that has a fix,
writes them under the image's exact reference (`ghcr.io/u-ways/osp-smoke-api:<sha>`, with a comment
naming the CI run and the unfixed high findings left out, so a tag never scanned is denied) and its
commit, publishes them with `just apply-policies` and proves admission with a server dry run. It
prints the `git add` line: commit the two constraint files together with the release record.

## Capstone drill

```sh
just drill-capstone
```

Runs on the server, usually from the golden path's end state (production paused at step 1, the
recorded release as canary); measured on 2026-12-02, the analysis aborted a faulty canary 88 s after
it started. It does not call `drill-canary`, whose probe has no token, no repository-owned
Workload and no `buildSha`; it composes the same recipes and mirrors its order:

| Step | What it proves |
| --- | --- |
| `drill.pause-at-first-step` | Production is paused at step 1 with 1 canary and 3 stable pods (starting a canary if it was not) |
| `drill.split-measured` | 10–40% of 200 `/health` answers, each on a new connection, come from the canary |
| `drill.promote-completes` | `just promote-rollout` takes the canary to Healthy with every pod on its hash |
| `drill.abort-returns-to-stable` | A canary aborted while paused leaves every answer on the stable release; re-applying the record is Healthy with no new canary |
| `drill.auto-abort-on-errors` | With `FAULT_EVERY=2` on the canary and about 10 authenticated requests per second, the AnalysisRun fails and the Rollout aborts with no abort command; the time to abort is recorded |
| `drill.reset-healthy` | Production is Healthy on the release in `releases/`, with the start-of-run overrides, and `releases/` unchanged |

A canary starts only by applying the production binding built from the committed record, with the
drill's entries appended to the record's own override list. When the component has an older release
with another image, the canary binds it and answers are told apart by `metadata.buildSha`; with a
single release, the canary is the recorded release with `FAULT_EVERY=1000000` (it faults nothing in
practice, but its `/health` reports WARN), and answers are told apart by `/health` status. Whatever happens, including Ctrl+C, a
restore binds the recorded release again, runs `retry` if the Rollout aborted or `promote --full`
if the recorded release is a paused canary, and waits for Healthy before the drill exits (130 when
interrupted).

## End-to-end proof and evidence

```sh
just prove-capstone                                  # on the running platform
just prove-capstone --rebuild=yes --confirm=yes      # from an empty cluster
just record-evidence
```

`prove-capstone` records the platform verify layers (`platform = true`), golden path,
controller proof (`just test-team-tenancy`), drill and full verify in
`.evidence/capstone/<timestamp>-prove/`. The [evidence layer](#the-evidence-layer-any)
can read existing client recordings. Only the walkthrough creates them.
A failing proof phase stops the later
proof phases; the final verify always runs. With `--rebuild=yes --confirm=yes` it first runs
`just delete-cluster`, `just create-platform`, `just apply-drill` and `just apply-releases` (which
skips the demo app's record until the golden path registers it again), then logs in with the new
automation secret: the rebuild made new client secrets and signing keys, so the operator's own occ
token no longer works. The client-credentials token is exported as `OSP_OPENCHOREO_TOKEN` to every
later layer (`osp` reads it before the occ context) and fetched again before each phase.

`record-evidence` writes `docs/evidence/capstone-proof.md` and `.json` from the newest complete,
passing proof (date, commit, versions, phases, stage durations, rubric and every check), refuses a
partial or failed run, refuses output that still holds a home path, the user name, the server's
host name or a token, and prints the `git add` line. It never commits.

## Demo

Keep a complete workstation `just verify` report for `just run-demo verify`. Thirty
minutes before the show, run `just prepare-demo` for the reset, tunnel checks and fast
layers. Follow the [demo script](demo-script.md) for the separate Teams preflight and
each timed step. `just run-demo` lists the steps and `just run-demo reset` returns to
the start state after a rehearsal.
