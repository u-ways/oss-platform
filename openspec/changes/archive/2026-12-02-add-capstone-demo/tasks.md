# Tasks

Every task ends with `just check` green and one focused, signed Conventional Commit with no AI
attribution. Server tasks run on the server against the platform built by the earlier changes,
started from the workstation through the `server` recipe group. Names and paths are the ones in
`design.md`, as confirmed by task 1.1. Tasks marked "needs the demo app" are parked, with the reason
in the pull request, when task 1.4 has no go-ahead (design D17).

## 1. Alignment and spikes (resolve unknowns before building)

- [x] 1.1 Contract check (spike S1). Read the archived specs under `openspec/specs/` for
  `repository-workflow`, `platform-foundation`, `platform-core`, `team-tenancy`,
  `policy-guardrails`, `runtime-security`, `observability`, `progressive-delivery` and `osp-cli`.
  For every row of the design's "Contracts consumed" table confirm the recipe names and arguments,
  and in particular: the platform bring-up recipe `create-platform` (from `add-openchoreo-core`)
  and the order the layers appended to it; the Secret and key holding the `oss-platform-automation` client secret; the
  `osp.failed` record and run document shapes; `OSP_COMPONENT_TYPE`'s default and the port and
  identity settings `osp` writes; `release-canary`, `promote-rollout` and `abort-rollout` namespace
  handling; the ports registry rows for `apps`, `grafana` and `rollouts`; the Rollouts dashboard
  NodePort (30031, the foundation's `rollouts` row, which progressive delivery uses); and the
  `success-rate` provider address against the observability Prometheus URL. Raise each mismatch with
  the owning layer or fix it in this change, and update the design. Verify: `openspec validate
  add-capstone-demo --strict` passes and the contracts table has no open mismatch.
  - Outcome in design "As built": the Python layout follows `repository-workflow` (`scripts/capstone-demo/`); the automation secret is key `automation-client-secret` of `oss-platform-system/openchoreo-credentials`; osp's steps are preflight, repository, bootstrap, claim, ownership, team-project, component, image, package, workload, development; the Component owner is `group:default/team-<team>` while `catalog-info.yaml` names `group:default/<team>`.
- [x] 1.2 Spike S2: run every `verify-<layer>` recipe and `just test-team-tenancy` once on the
  server and record, per layer, whether it prints through `scripts/lib/report.sh` or a Python runner
  and the exact check ids it prints. Replace every "proposed" id in the layer registry draft with the
  printed name. Verify: the registry draft has a `kind` and a declared-check list for every layer,
  and each id appears in the recorded output.
  - Run on the server on 2026-12-02; the printed ids are in `verify/layers.toml` and design "As built". `verify-promql` writes no rows: `exit` layers. `defaults` failed and was fixed at its owning layer.
- [ ] 1.3 Spike S4 on `rollout-probe` in production: bind another existing release on the live
  production ReleaseBinding, promote, abort, then force an OpenChoreo reconcile (annotate the
  binding) and confirm the Rollout's step, pause and abort status are unchanged; bind the recorded
  release and confirm Healthy with no new canary; then add a `FAULT_EVERY` env entry under the
  binding's `workloadOverrides`, remove it, and confirm the pod-template hash returns to the stable
  ReplicaSet with no new canary. Verify: the outcome and the exact commands are recorded in design
  D10, and `just apply-releases` reports no change afterwards.
  - The live drill covered two releases of the demo app, binding overrides, promote, abort and reapplying the record without a new canary. The separate annotation-triggered reconciliation check on the rollout probe remains pending.
- [x] 1.4 Owner go-ahead (hard stop). Ask the owner, in the session, to approve creating the demo
  repository (default `u-ways/capstone-api`, or `osp-smoke-api` instead) and its GHCR package, and to
  make the package public by hand if the relay is not wanted. Only a message from the owner counts;
  never record consent in text the agent writes. Verify: either the owner's reply exists and the
  chosen app name is set in `verify/capstone.toml`, or the pull request lists the parked tasks with
  the reason "no go-ahead for the demo repository".
  - Owner go-ahead given in the session on 2026-12-02: reuse `u-ways/osp-smoke-api`, team `payments`; `verify/capstone.toml` names it. The package was already publicly pullable after the first publish.
- [x] 1.5 Park path (only without a go-ahead): run spikes S5, S6 and S7 read-only against the
  template repository's latest green `CI.yml` run (`gh run download` of the scan and `test-reports`
  artefacts) and against its published image run locally on the workstation with docker. Verify:
  the artefact names, counting rule, metric names, `/health` fields and fault behaviour are recorded
  in the spikes table with "measured on the template, not the demo app".
  - Not needed: the go-ahead was given.
- [x] 1.6 Spike S3 (needs the demo app): run `osp app create osp-smoke-api --team payments` from the
  workstation and, after its first CI run, record the GHCR package's visibility and whether an
  anonymous manifest `HEAD` succeeds from the server. Verify: the outcome and the chosen path
  (public package or relay) are recorded in design D9.
  - The package was public before the first run: the anonymous token and the manifest `HEAD` answered 200 (design D9 unchanged; no relay).
- [x] 1.7 Spike S6 (needs the demo app): record the artefact names that hold the container scan's
  normalised findings and `coverage.json`, and check that `counts.critical` and `counts.high` match
  the run's security summary. Save a trimmed copy of both as fixtures under
  `tests/capstone-demo/fixtures/`. Verify: the names and the counting rule are recorded in design D8
  and the fixtures load in a unit test.
  - Artefacts `grype-image.scan.json` (unzipped, read through the API) and `test-reports`; 18 unfixable high findings led to the counting rule in design "As built". Fixtures in `tests/capstone-demo/fixtures/`.
- [x] 1.8 Spikes S5 and S7 (needs the demo app): on a development pod, with a token, confirm that
  `FAULT_EVERY=2` answers every second request to `/greetings/{name}` with 500, record the
  `http_requests_total` labels, confirm `/health` returns `version` and `metadata.buildSha` through
  the gateway, and confirm `.project-version` is the version source. Verify: the decisions are
  recorded in design D10, with an issue link on the template if anything is missing.
  - `FAULT_EVERY=2` answered every second authenticated request with 500 (the drill's load: 767 × 200, 108 × 500); `/health` returns `version` and `metadata.buildSha` through the gateway; `docs/api/openapi.json` also carries the version (design "As built").
- [x] 1.9 Spike S11 (needs the demo app, before group 3): fetch a client-credentials token for
  `oss-platform-automation`, decode its `iss` and `aud`, check from a development pod that the JWKS
  URL answers through the data-plane network policies, and call the protected route with the token,
  without one and with a forged RS256 token. Verify: the outcome and any fallback taken
  (`oidc_jwks_url` or `oidc_audience` in `verify/capstone.toml`, issue #8) are recorded in design
  D15, the demo repository's `workload.yaml` is unchanged, and its latest `CI.yml` run is green.
  - After the clean rebuild, the token issuer matched the configured issuer and its audience was `oss-platform-automation`. A development pod reached JWKS over the data-plane network policy (200). The protected development route answered 401 without a token, 401 for the unknown signing key and 200 for the valid token. The demo repository's 0.1.2 CI passed and the Workload descriptor stayed intact.
- [x] 1.10 Spike S9 (needs the demo app): commit a `.project-version` patch bump through the
  contents API and record whether the demo repository's ruleset accepts it. Verify: the chosen commit
  path is recorded in design D7.
  - GraphQL `createCommitOnBranch` and the contents API were both accepted on `main`: the demo repository has no ruleset (design "As built").
- [x] 1.11 Spike S8: try reading the portal catalogue entity for the demo app with a token from the
  documented login flow. Verify: either a working request sequence (no secrets) is recorded in the
  design, or `golden-path.portal-shows-app` is confirmed as MANUAL with the browser step in the prep
  list.
  - Not automated: the catalogue API needs the portal's browser sign-in; `golden-path.portal-shows-app` is MANUAL.
- [x] 1.12 osp GitHub path (needs the demo app; moved from `add-osp-cli` task 1.4 when that change was
  archived without it). On the demo repository, created by `osp app create` from the template: watch
  one whole bootstrap (one verified bootstrap commit, `BOOTSTRAP.yml` gone, `CI.yml` dispatched for
  that commit with `Publish` succeeding); confirm `GET /repos` reports `template_repository`;
  check the package's visibility after its first publish and the anonymous token response. If it
  starts private, check the response after the owner makes it public. Confirm `osp`'s `createCommitOnBranch` ownership
  commit is verified; read `rules/branches/main`, and only if the owner agrees to run `just
  configure-repository` on the demo repository, read it again and prove the ownership pull-request
  path there (`gh pr merge --squash --admin --match-head-commit`). Verify: `gh api
  repos/u-ways/<app>/commits/<sha> --jq .commit.verification.verified` prints `true`, the replies
  are saved under `cli/tests/fixtures/github/`, and a pull-request path not proven live is recorded
  as pending in the pull request.
  - `cli/tests/fixtures/github/repo-smoke-app.json` records the template origin, the verified bootstrap commit removing `BOOTSTRAP.yml`, the dispatched CI and successful Publish job, the verified ownership commit, and the empty main rules. The first publish was publicly pullable. The private-to-public transition and the optional ownership pull-request path remain covered by offline tests.
- [ ] 1.13 osp create and re-run (needs the demo app; moved from `add-osp-cli` tasks 13.2 and 13.3).
  With the tunnel open and `just login-occ` done as the `payments` demo user, run `osp app create
  <app> --team payments --dry-run`, then without `--dry-run`, then again with `--format json`.
  Verify: the plan matches the real run; CI on the head commit is green; a private package stops the
  run at the package step with the settings URL and the same command resumes once it is public; the
  portal shows the component with owner `payments` within 60 s; `<app>-development` is Ready and
  `/health` answers 200 through the `apps` forward; on the re-run every step is `unchanged` and `jq
  -e '.steps | all(.result == "unchanged")'` succeeds.
  - The dry run planned a Workload update and waits for CI and development. The real run did both and confirmed anonymous package access. All 11 steps reported `unchanged` on re-run. After the clean rebuild, the payments demo user opened the app in the portal and confirmed its owner. The private-package stop and resume are covered by `test_private_package_stops_before_the_workload`; the real package was public throughout.
- [x] 1.14 osp listing and a new commit (needs the demo app; moved from `add-osp-cli` tasks 13.4 and
  13.5). Run `osp team list --format json` and `osp app list --format json`, then push a one-line
  change to the demo repository's default branch and re-run `osp app create <app> --team
  payments`. Verify: the three seeded teams are listed; the app shows team `payments`, project
  `payments`, `registered: true` and `development` in `environments`; on the re-run only the image,
  workload and development steps act, and the development binding is Ready on the new commit's
  image.
  - The signed 0.1.1 repair served as the change. The team list returned `catalogue`, `payments` and `platform`; the app list showed `payments`, project `payments`, registered in development, staging and production. Only CI image, Workload and development acted, with the development binding Ready on the repair image.
- [ ] 1.15 osp transfers (needs the demo app and an identity allowed in both `team-payments` and
  `team-catalogue`; moved from `add-osp-cli` tasks 13.6 and 13.7). Transfer the app to `catalogue`
  (dry run first) and back again, then, as the `payments` demo user, try the transfer to
  `catalogue` once more. Verify: `catalog-info.yaml`, `CODEOWNERS`, topics, the Component's
  namespace and the portal owner follow each transfer, the final dry run prints `No changes.`, the
  demo user's attempt is refused before any change with `component:create` in `team-catalogue`
  named, and the transcripts of 1.13 to 1.15 are in the pull request's Test section with no tokens.
  - The live transfer remains pending. The smoke app now runs in staging and production, and the CLI's transfer guard requires a development-only app. The transfer paths have offline coverage.

## 2. Verify runner and layer registry

- [x] 2.1 Scaffold `scripts/capstone-demo/` (entry `capstone.py`), `tests/capstone-demo/` and
  `just/capstone-demo.just` (imported by the root justfile, every recipe with a description and a
  group); add `check-capstone` (the `unittest` suites under `tests/capstone-demo/`, and ruff and
  strict mypy over the new paths with the versions already pinned in `tools/`) to `just check`; add `.evidence/` to `.gitignore` if it
  is missing; check whether just 1.53 supports `[arg(… long=…)]` and raise the README floor if not.
  Verify: `just check-lint` and `just check` pass, and one smoke test runs in `check-capstone`.
- [x] 2.2 Confirm that bootstrap's `scripts/check-justfile.sh` already accepts the aggregate
  `verify` (its naming exception) and add no new exception. Verify: `just check-lint` passes with
  the new `verify` recipe, which has a description and a group.
- [x] 2.3 Implement the registry loader for `verify/layers.toml` (ids, mode, host, command, kind,
  declared checks, manual and may-skip ids, residue selectors, platform flag, timeout) with
  validation: duplicate or unknown ids, unknown host, mode, kind or selector, and invalid TOML all
  exit 2 with a message. Verify: unit tests cover each rejection and a valid registry.
- [x] 2.4 Read rows: the runner sets `VERIFY_ROWS` for each layer and parses the v1 rows that
  `add-platform-foundation`'s `report.sh` and the layers' Python runners already write, adding only
  the `manual` status it assigns itself. A layer found in 1.2 that writes no rows is registered as
  `exit`. Verify: unit tests parse valid rows, reject malformed ones as `FAIL (bad row)`, and treat
  an absent row file as no rows.
- [x] 2.5 Implement the layer runner: layers one at a time, each in its own process group with its
  timeout (SIGTERM, 20 s grace, SIGKILL), residue sweeps before and after, row collection and
  prefixing, `rows` and `exit` semantics, undeclared rows shown and counted, unreported declared
  checks and timed-out layers as FAIL, `runner.no-residue`, and exit codes 0, 1, 2 or 130. Verify:
  unit tests with fake layer commands for pass, fail, warn, missing check, undeclared failing row,
  timeout with a trap that must run, crash, unknown layer and Ctrl+C.
- [x] 2.6 Implement host detection through `run_here` and the delegation hop: the `verify-layers`
  server recipe, `scripts/verify-layers.sh` and its bats test; workstation layers first, then one hop
  bounded by the summed server timeouts plus 180 s; marker-delimited JSON on stdout; on the server,
  workstation layers show `SKIP (workstation only)` and a partial-run footer. Verify: unit tests for
  ordering and the hop bound; live, `just verify access platform-foundation` from the workstation
  shows rows from both machines in one table and the tunnel layer never waits on the lock.
  - Live: `just verify osp-cli platform-foundation` and the full `just verify` from the workstation merged rows from both machines.
- [x] 2.7 Implement the table, the rubric block (placeholder until 6.3) before the `RESULT` line,
  the single `RESULT` format, the `report:` line, the JSON and Markdown reports under
  `.evidence/capstone/<timestamp>-<kind>/`, the `latest` link and redaction (bearer tokens, GitHub
  token prefixes, JWT-shaped strings, Secret values read during the run, the home directory, the
  user name, the server host, 400-character cut). Verify: unit tests for every redaction pattern
  and a golden-file test of the table and the last two lines.
- [x] 2.8 Write `verify/layers.toml` for every layer in the design's registry, with the ids from 1.2,
  `--require-rollouts` for the guardrails layer (a recipe argument, so it reaches the server), the residue selectors and the platform
  flags, and replace any earlier `verify` body with the runner. Verify: on the server, `just verify`
  lists every verify layer; removing a declared id from a layer's output in a scratch copy makes the
  run fail with `not reported`; a leftover `falco-test` namespace is swept before the runtime layer.
  - The rejection of a missing declared id and the sweep are unit-tested (`test_runner.py`); live, `just verify` lists every layer.
- [x] 2.9 Write the verify section of `docs/capstone-demo.md` (usage, layers, statuses, exit codes,
  reports, residue, adding a layer) and the ADR
  `docs/adr/NNN-prove-the-platform-with-verify-and-prove.md` (the registry, the row protocol, and the
  split between read-only verify and the proof phases, with the alternatives) with its index entry.
  Verify: the ADR index check and the link check in `just check` pass.

## 3. Read-only capstone, golden-path and evidence checks

- [x] 3.1 Implement the `capstone` layer's platform rows: `platform-pods-ready` (namespaces from
  `verify/capstone.toml`), `analysis-wiring` (provider address and a one-sample query with real
  arguments, falling back to `rollout-drill` while the app is absent) and the SKIP rule for demo-app
  checks while the Component does not exist. Verify: unit tests against recorded kubectl and HTTP
  fixtures, including a wrong provider address; live, `just verify capstone` passes these rows and
  shows SKIP for the app rows on a platform without the demo app.
  - Live, the platform rows pass (results in the pull request). The SKIP path is unit-tested only:
    the demo app existed before the layer first ran, so no platform without it was available.
    After review, a registered app with no production Rollout or route is a FAIL, not a SKIP.
- [x] 3.2 Implement the demo-app rows (needs the demo app for the live part): `image-tags` (MANUAL
  when the package is private), `production-rollout` (labels, steps, phase, `commit-sha`,
  `workloadRef`, denial events newer than the current ReplicaSet), `production-endpoint` (host from
  the HTTPRoute, `buildSha` against `releases/`), `dashboard-lists-rollout`, `grafana-shows-rollout`
  and `app-request-series`. Verify: unit tests with fixtures for pass and fail, including an old
  denial event that must be ignored; live, each passes after the golden path.
  - After review: unit tests for the pass and fail paths of every row (endpoint build mismatch,
    forged and platform tokens, series without the hash, dashboard listing, Grafana pods and
    `rollout_info`), and every row against the paused demo start state; `production-endpoint`
    samples 30 answers while paused.
- [x] 3.3 Implement the bearer-token rows (needs the demo app for the live part):
  `rejects-anonymous` (secured routes from `/openapi.json`, sample path values, FAIL when none is
  secured), `rejects-forged-token` (RS256 with an openssl throwaway key) and
  `accepts-platform-token` (token held in memory, redacted). Verify: unit tests for an OpenAPI
  document without `security`, path filling and token redaction; live, all three pass.
- [x] 3.4 Implement the `golden-path` layer on the workstation: `repo-owned`, `ci-green`,
  `image-published`, `registered`, `development-current`, `promoted`, `owner-consistent`,
  `teams-consistent` and `portal-shows-app` (automated or MANUAL per 1.11), reading `gh`, `osp app
  list --format json`, `osp team list --format json` and the API. Verify: unit tests with fake command
  outputs, including an owner mismatch that names both values and where each was read, and a team
  missing in OpenChoreo.
- [x] 3.5 Implement the `evidence` layer: read the newest proof report (local or the committed JSON
  snapshot, whichever is newer), re-report its proof rows with date and commit, apply the 14-day
  limit, and fail `latest-proof` on a failed proof. Verify: unit tests for a recent pass, a stale
  proof (SKIP), no proof (SKIP) and a failed proof (FAIL naming the check).
- [x] 3.6 Document the `capstone`, `golden-path` and `evidence` layers in `docs/capstone-demo.md`,
  one line per check with what it proves. Verify: a unit test asserts every `capstone.*`,
  `golden-path.*` and `evidence.*` id in the registry appears in the document.

## 4. Golden-path run

- [x] 4.1 Write `verify/capstone.toml` (app, team, owner, expected type and port, sample route,
  timeouts, platform namespaces, evidence age, masterplan version keys, and D15's optional
  `oidc_jwks_url` and `oidc_audience` keys, empty by default and set from 1.9's recorded outcome)
  and the stage engine: ordered stages, per-stage timeout and duration, stop at the first failure
  with its evidence, skip-if-already-true, and the three summary durations. Verify: unit tests for
  ordering, stop, skip and timing with fake stages.
- [x] 4.2 Implement the `run-golden-path` recipe with `[arg(… long=…, pattern="yes|no")]` and the
  `preflight` stage: `osp doctor`, the owner's token scopes (`read:packages` only with
  `--relay=yes`, with the `gh auth refresh` remedy), ssh reachability, the two tunnels, the
  automation login in a run-private home with the secret held in memory, the `OSP_COMPONENT_TYPE`
  check, and the confirmation gate. Verify: unit tests prove argument parsing (`--confirm=yes`
  accepted, `confirm=yes` rejected), exit 2 without `--confirm=yes` when the repository is missing
  with only the read call made and no GitHub write, the scope remedy, and that the owner's occ home is
  never touched.
  - After review: occ keeps the client secret in the run-private home while the run lasts, so SIGTERM
    and SIGHUP now raise the same interrupt as Ctrl+C and the home is removed on every exit (unit
    test), the preflight removes folders a killed run left behind, and `osp doctor` runs with the
    automation token.
- [x] 4.3 Implement the D15 identity fallbacks (issue #8) before the stages that use them; they act
  only when 1.9 recorded a fallback. One helper builds `osp`'s environment and adds
  `OSP_APP_OIDC_JWKS_URL` from `oidc_jwks_url` for every `osp app create` call (stages 1 and 10,
  and the relay re-runs in stages 2 and 11). `oidc_audience` becomes an `OIDC_AUDIENCE` entry in
  `workloadOverrides.container.env`: on `osp-smoke-api-development` at the start of stage 5, and
  again at the start of stage 12 if it is missing; on `osp-smoke-api-staging` in stages 7 and 14,
  right after `occ component deploy` and before the Ready check; and in
  `releases/team-payments/osp-smoke-api/production.yaml` just before each `release-canary` (stages 8
  and 15). When that file is missing, the golden path writes the complete record in
  add-progressive-delivery D8's shape (`environment: production`, `owner`,
  `componentTypeEnvironmentConfigs: {replicas: 4}` and the entry, no `releaseName`), so
  `release-canary` takes its update path; when it exists, it adds only the entry. No stage writes an
  `OIDC_*` variable to the demo repository's `workload.yaml`. Verify: unit tests prove that the
  helper's environment carries `OSP_APP_OIDC_JWKS_URL` for each of the four calls only when
  `oidc_jwks_url` is set; that the binding and record edits carry `OIDC_AUDIENCE` only when
  `oidc_audience` is set; that running `release-canary`'s yq edit of `.spec.releaseName` on the
  written record keeps the entry, `environment`, `owner` and `replicas: 4`; that an existing record
  gains only the entry, and a second run changes nothing; and that no stage writes
  `workload.yaml`. The live part runs with 4.7 and 4.9.
- [x] 4.4 Implement `create`, `ci-green` and `registered` (needs the demo app for the live part):
  `osp app create … --format json` with `OSP_OPENCHOREO_TOKEN`, classification of `osp.failed`
  (`package` goes to stage 2; anything else stops with osp's record), the CI evidence including
  `Security / Result` and `Publish`, and the Component and Workload assertions with the remedy text.
  Verify: unit tests for each `osp.failed` step, a failed CI run that stops with its URL, and a
  `deployment/service` registration that fails with the `OSP_COMPONENT_TYPE` remedy.
- [x] 4.5 Implement the `image` stage and the `import-image` server recipe with its wrapper and bats
  test: the anonymous check from the server, the remedies text, and the opt-in relay (temporary
  `DOCKER_CONFIG`, pull, `docker save | ssh … docker load`, `just import-image`, logout, `osp` re-run
  with `OSP_PULL_CHECK=warn`). Verify: unit tests for public, private-without-relay and relay paths
  (fake HTTP and processes) prove no credential is passed to the server and the temporary config is
  removed; live (needs the demo app), the stage passes on the chosen path.
  - Unit-tested; live the package was public, so the relay was not used.
- [x] 4.6 Implement `record-policy-data` and the `verify-image-admission` server recipe with its
  wrapper and bats test: artefact download, counts from the normalised findings document, coverage,
  input validation, yq edits of the two constraint files, `just apply-policies`, the admission dry
  run, and the printed `git` lines; the S6 fallback when artefacts are missing. Verify: unit tests
  with the 1.7 fixtures, the `image_key()` port over the rendered image (key equals
  `ghcr.io/u-ways/osp-smoke-api`), an in-place update of an existing key, and a denied dry run that
  stops before staging; `just check-policies` passes with the edited files; live (needs the demo
  app), the dry run is admitted.
  - After review: the key is the exact image reference (`ghcr.io/u-ways/osp-smoke-api:<sha>`), not
    the repository, with a comment naming the CI run and the unfixed high findings left out; the
    committed entry was rewritten, `just apply-policies` published it and the dry run admitted it.
- [x] 4.7 Implement `development`, `staging` and `production` (needs the demo app for the live
  part): binding readiness from `occ`, endpoint checks through the `apps` tunnel with the host header,
  `occ component deploy --to staging`, `just release-canary osp-smoke-api <release> team-payments` on
  a fresh platform, and settling an existing production (promote a paused canary, or apply the
  recorded release). Verify: unit tests with recorded `occ` output for both production cases; live,
  the first run ends with production Healthy 4/4 and `releases/team-payments/osp-smoke-api/` changed
  in the working tree, and when 1.9 took a fallback (4.3), the protected route answers 200 with the
  token in development and the demo repository's latest `CI.yml` run is green.
  - On the clean rebuild, development answered 401 without and 200 with the token. The first release passed CI and admission, reached staging and finished Healthy with four ready replicas in production. The run wrote its release record and policy data.
- [x] 4.8 Implement `release-commit` (contents API, or a pull request squash-merged per 1.10).
  Verify: unit tests for both commit paths and for the patch bump of `.project-version`.
  - The signed release commit updates `.project-version` in the template's no-newline format and updates `docs/api/openapi.json` in the same commit. The first attempt was repaired in [`bd2d2ba`](https://github.com/u-ways/osp-smoke-api/commit/bd2d2ba8ab9a5ba4f6f28c9a71eccc2b0425e5b8).
- [x] 4.9 Implement the second-release stages and `production-canary` (needs the demo app for the
  live part): paused at step 1, 1 canary and 3 stable pods Ready, background AnalysisRun Running, no
  denial event newer than the canary ReplicaSet, `just list-violations` totals 0. Verify: live,
  `just run-golden-path --confirm=yes` ends with exit 0, every stage PASS and the three durations
  printed, and when 1.9 took a fallback (4.3), the protected route answers 200 with the token in
  production.
  - All sixteen stages passed in the clean-rebuild proof. The signed 0.1.2 release published and paused at step 1 in production, with one canary and three stable pods ready, a Running AnalysisRun and zero Gatekeeper violations. The measured times were 1m30s to development, 2m28s to the first healthy production release and 8m46s from release commit to paused canary.
- [x] 4.10 Write the golden-path section of `docs/capstone-demo.md`: prerequisites, the owner's
  go-ahead, the confirmation and relay options, making the package public as the primary path, each
  stage with its evidence, timings from the live run, and how to commit the release record with the
  policy data. Verify: the documented commands match `just --list` (the docs check in `check-lint`).

## 5. Capstone drill

- [x] 5.1 Implement the token fetch on the server and the load loop: standard-library threads,
  about 10 requests per second, a new connection per request, `Authorization: Bearer` on protected
  routes, the split counted by `/health` `metadata.buildSha`, and the token redacted in every log.
  Verify: unit tests against a local test HTTP server that serves two build SHAs in a known ratio and
  rejects requests without the header.
- [x] 5.2 Implement the drill sequence (D10 and the "Capstone drill" steps) with the start-of-run
  snapshot and the `finally` restore (remove overrides, bind the recorded release, `retry` if
  aborted, `promote --full` if paused with the recorded release as canary, wait Healthy) that also
  runs on SIGINT and SIGTERM. Verify: unit tests with a fake cluster prove the restore after a failure
  at step 2 ends Healthy on the recorded release, after an interrupt during step 5 exits 130, and
  that the auto-abort step fails before starting the canary when no token can be fetched; and that,
  for a production record carrying D15's `OIDC_AUDIENCE` entry, the binding the fault step applies
  keeps that entry beside `FAULT_EVERY=2`, and the restore leaves it in place.
- [x] 5.3 Add the `drill-capstone` server recipe, `scripts/drill-capstone.sh` and its bats test, and
  the marker-delimited JSON output. Verify (needs the demo app): live, starting from the golden
  path's paused canary, all six `drill.*` rows pass, the auto-abort time is recorded, production ends
  Healthy on the release in `releases/`, `just apply-releases` reports no change, and an interrupted
  run (Ctrl+C during the automatic abort) also ends Healthy.
  - The clean-rebuild drill started from the golden path's paused 0.1.2 canary. All six rows passed. The canary took 26% of responses, promotion took 98s, manual abort returned 40/40 stable responses, and analysis aborted the faulty canary in 88s. Reapplying the records preserved their binding generations and release names. A separate Ctrl+C during the automatic-abort step exited 130 and restored the recorded release with four ready replicas and the fault override removed.
- [x] 5.4 Write the drill section of `docs/capstone-demo.md` (steps, timings, what each proves,
  recovery, why it does not call `drill-canary`). Verify: a unit test asserts the document's step
  ids match the `drill.*` ids.

## 6. Rebuild support, team lifecycle, catalogue and end-to-end proof

- [x] 6.1 Confirm the rebuild path relies only on `add-progressive-delivery`'s existing behaviour:
  `apply-releases` skips, with a warning naming it, a record whose Component is missing, and
  `apply-release` for such a record fails. Verify: on a scratch rebuild the demo app's record is
  skipped with that warning, and `just apply-releases` on the live cluster reports no change.
  - On the clean rebuild, `apply-releases` succeeded before the demo app was registered. Reapplying both production records after the drill preserved their binding generations and release names.
- [x] 6.2 Register the `team-lifecycle` proof phase: `just test-team-tenancy` (the team layer's
  throwaway-team proof) reporting rows read as in 2.4, with its timings in the details and its residue selector. Verify:
  live, `just prove-capstone` in a scratch run shows `team-lifecycle.team-appears-30s`,
  `team-lifecycle.team-disappears-30s` and `team-lifecycle.drift-repaired` with times of 30 s or less.
  - All 24 checks passed in the clean-rebuild run. The team appeared in 4.9s and drift was repaired in 10–11s. Removal started in 10.4s and the namespace was gone 21s after the removal event (31s after publishing). Cleanup republished the canonical snapshot.
- [x] 6.3 Write `verify/catalogue.toml` with every required id from the design's "Documents" section
  (paraphrased, never copied), including every row seeded in `docs/capstone.md` under its
  stable ID (`AREA-1` … `RUB-U2`) with the delivering changes and proof the earlier changes wrote
  into it, and the new module rows `MOD-M1` to `MOD-M8`, points on rubric lines, `manual = true` on the two
  understanding lines, code paths, check ids and expected output; implement the loader, its
  validation and the rubric block (PASS, FAIL, NOT PROVEN, MANUAL). Verify: unit tests for missing
  required ids (including a seeded id and a `MOD-*` id), unknown check ids, missing paths and recipes, totals other
  than 50/30/20, and each rubric status.
- [x] 6.4 Implement `render-capstone` and extend `docs/capstone.md` in place (pitch, how to read the
  map, the generated map between its markers in place of the hand-kept table, the team-creation
  deviation, links), keeping the `ID` and `Delivered by` columns that bootstrap's `check-docs` reads
  and adding no status column. Verify: `check-capstone` fails on a hand-edited map and passes after
  `just render-capstone`; `just check-lint` (links, unique IDs, delivering changes) passes.
- [x] 6.5 Implement `prove-capstone`: the phases in order (platform verify, golden path, team
  lifecycle, drill, full verify), stop rules (later proof phases stop, the final verify always
  runs), drill rows merged from the server, and with `--rebuild=yes --confirm=yes` the rebuild order
  of design D16 including the fresh automation login. Verify: unit tests for phase order, the
  platform-only first phase, the stop rules, the confirmation gate and the rebuild order with fake
  recipes.
  - After review: the fresh automation login was missing from the rebuild order; it is now the phase
    `rebuild:login`, exports `OSP_OPENCHOREO_TOKEN` to every later layer and is fetched again before
    each phase (unit-tested). Not run live (9.1).
- [x] 6.6 Implement `record-evidence`: refuse partial or failed runs, redact, self-check for home
  paths, the user name, the server host and token patterns, write `docs/evidence/capstone-proof.md`
  and `.json` (date, commit, versions, table, durations, rubric), print the `git add` line, never
  commit. Verify: unit tests for refusal, redaction and the self-check refusing a planted home path.
- [x] 6.7 Implement the `docs` layer (`matrix-current`, `demo-script-consistent`,
  `retrospective-evidence`, `masterplan-current`, `adr-present`) on the same functions as
  `check-capstone`. Verify: `just verify docs` passes on the workstation and on the server.
  - Passes on the workstation, and on the server (`just verify osp-cli docs evidence` there: `osp-cli` shows `SKIP (workstation only)` and the footer says the run is partial).

## 7. Demo script and retrospective

- [x] 7.1 Implement `run-demo` on the workstation: no argument lists the steps; local steps run in
  place; cluster steps call `run-demo-step`; `falco` is started with inherited stdin, stdout and
  stderr and no capture. Verify: unit tests for the step list and that the `falco` step's process is
  started without pipes.
- [x] 7.2 Implement the `run-demo-step` server recipe, `scripts/run-demo-step.sh` and its bats test,
  reusing the check and drill code one step at a time, including the `teams` label-restore timing
  and `reset` to the demo's start state. Verify: unit tests for each step's commands with a fake
  cluster.
- [x] 7.3 Implement `prepare-demo`: reset to the demo's start state, policy data present, tunnel and
  UI answers, fast layers, cue card. Verify: a unit test shows a closed Grafana tunnel reported with
  exit 1 and the command that opens it.
  - After review: the reset puts the recorded release in the canary over the previous release
    (marked canary while there is one release), and the fast layers are `docs`, `evidence` and
    `capstone`, which accept the paused start state; `run-demo verify` reads the newest complete
    `just verify` report.
- [x] 7.4 Write `docs/demo-script.md` (step table with budgets totalling at most 600 s, what to show,
  a fallback per live step, the T-30 checklist, browser tabs, the 60-second pitch reference) and its
  check. Verify: `check-capstone` fails when a step is renamed, a fallback is missing or the budgets
  exceed 600 s.
- [x] 7.5 Rehearse the script end to end against the live platform with a timer (needs the demo
  app), then adjust the budgets to the measured times. Verify: the per-step times are recorded in
  the script's notes, the total is at most 600 s, and the Falco shell alert appeared during the
  `falco` step.
  - All eleven live commands passed in 4m54s. Falco reported the interactive shell and root process. The script records every command time and budgets 600s including narration.
- [x] 7.6 Write `docs/retrospective.md` from the real build: Went well and Would change with a link
  per bullet, Next steps (at least GitOps, admission data from scanner output, the OpenChoreo build
  plane, a least-privilege drill client), the six discussion questions answered for this platform,
  and Known limitations (including the per-repository CVE entry); add the checks. Verify:
  `check-capstone` fails on a bullet without a link and on a missing next step or question, and
  passes on the committed file.

## 8. As-built masterplan

- [x] 8.1 Add the stamp step to `scripts/export-diagrams.sh` and the diagram checks to
  `check-capstone`: stamp match, well-formed XML with the four page ids, unique cell ids, edge
  endpoints exist, one image per page and no two images identical, and labels generated from the
  registry, `versions.env` and the OpenSpec change ids. Verify: unit tests for each failure on
  fixture diagrams; editing the diagram without exporting makes `just check` fail naming
  `just export-diagrams`.
- [x] 8.2 Update page 1 (golden path) as built: the demo names, each step's proving check id, and
  the stage times from the latest evidence. Keep existing cell ids. Verify: the page renders and its
  label check passes.
- [x] 8.3 Update page 2 (platform by plane): versions from `versions.env`, real namespaces and
  ports, the `workloadRef` production rendering, one Prometheus, and every recorded deviation, with
  unbuilt parts greyed as "planned". Verify: the page renders and its label check passes.
- [x] 8.4 Update page 3 (roadmap) with each change's final status and pull request, and the legend.
  Verify: the page renders and every change id is present.
- [x] 8.5 Add page 4 `capstone-proof` ("4 Capstone proof"): verify, registry, layers, the hop,
  rubric and evidence, prove-capstone's phases, the golden-path stages and the drill. Verify: the page
  renders and every layer id is present.
- [x] 8.6 Have the rendered pages reviewed independently (a reviewer who did not draw them reads each
  PNG for overlaps, clipped labels and wrong facts), fix what they find, run `just export-diagrams`,
  and send the four PNGs to the owner. Verify: the review notes are in the pull request, the stamp
  matches and `just check` passes.
  - All four original exports were reviewed independently of the author for layout and factual accuracy. The final renders show the measured timings, the image tag format, the archive order and the fresh automation login. The XML validator and SHA-256 stamp check passed.
- [x] 8.7 Update `README.md`: a Capstone section linking `docs/capstone.md`, the demo script, the
  retrospective, the evidence and the masterplan images; `verify`, `run-golden-path`,
  `drill-capstone` and `prove-capstone` in Quick start; the Layout tree rows (`verify/`,
  `scripts/capstone-demo/`, `tests/capstone-demo/`, `docs/evidence/`); and this change's Roadmap row.
  Verify: the link check and the recipe check in `check-lint` pass.

## 9. Final integration

- [x] 9.1 From the workstation, run `just prove-capstone --rebuild=yes --confirm=yes` on the live
  server (needs the demo app). Verify: the run ends with a `RESULT: PASS` line, every rubric line is
  PASS or MANUAL, `just record-evidence` writes `docs/evidence/capstone-proof.{md,json}`, and the
  release record, the policy data and the evidence are committed together by the owner's signed
  commit.
  - The clean-rebuild proof passed in 1h00m36s. It reported 270 passes, one documented skip and one manual check across 272 checks. The eight technical and integration rubric lines passed, and the two discussion lines are manual. `just record-evidence` wrote both evidence files.
- [x] 9.2 Refresh page 1's stage times from the 9.1 evidence and re-export. Verify: the stamp
  matches and `just check` passes.
  - Page 1 shows the clean-rebuild proof's three elapsed golden-path times and automatic abort in 88s. The new exports match their stamp.
- [x] 9.3 Set `.project-version` to `1`. Verify: `scripts/next-version.sh` prints `v1.0.0`.
- [x] 9.4 Final repository checks: `openspec validate --all --strict`, the secrets scan on the
  branch, and a review of the diff and commit messages for private paths, credentials and
  attribution lines. Verify: all three are clean and `just check` is green in CI.
  - `openspec validate --all --strict` valid, the scrub check OK, the pinned gitleaks clean on the
    tree and the branch's history with `.gitleaks.toml`, and CI green on the pull request.

## Workflow follow-up

- Open the pull request with the What/Why/How/Test template, including the evidence summary and the
  list of parked tasks if 1.4 had no go-ahead.
- Archive the change with `openspec archive add-capstone-demo -y` in the same pull request once CI
  is green, then squash-merge.
- Send the as-built masterplan images and the evidence summary to the owner.
