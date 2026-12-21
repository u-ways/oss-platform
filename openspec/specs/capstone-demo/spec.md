# capstone-demo Specification

## Purpose

The capstone has one verification entry point across every layer. The end-to-end
proof covers the golden path from a new app to a production canary, the teams
controller and the canary drill. Separate portal and CLI rehearsals follow team
requests to verified cleanup. The demo and retrospective present the evidence.

## Requirements

### Requirement: Single verification entry point

The platform SHALL provide `just verify`, which runs the live checks of every verify layer in the
layer registry, prints one table with a PASS, FAIL, WARN, SKIP or MANUAL status per check, then the
rubric summary, then the line `RESULT: PASS|FAIL  <n> layers, <n> checks: <p> pass, <f> fail, <s>
skip, <m> manual (<duration>)` and last the report path. It SHALL exit 0 only when no check failed,
and a failing check SHALL NOT stop the remaining layers.

#### Scenario: Every check passes

- **WHEN** an operator runs `just verify` on the workstation against a healthy platform with a recent passing proof
- **THEN** every row shows PASS, apart from rows the registry declares as `manual` or `may_skip`,
  which show MANUAL or SKIP, the second-to-last line starts with `RESULT: PASS`, the last line is
  `report: <path>`, and the command exits 0

#### Scenario: One check fails

- **WHEN** one check fails, for example because Gatekeeper admits a plain Deployment in production
- **THEN** that row shows FAIL with the check id and the reason, every other layer still runs and is
  reported, the second-to-last line starts with `RESULT: FAIL` and counts `1 fail`, and the command
  exits 1

### Requirement: Layer selection

`just verify` SHALL accept layer ids as arguments and run only those layers. An unknown layer id
SHALL be rejected before any check runs.

#### Scenario: Subset of layers

- **WHEN** an operator runs `just verify policy-guardrails progressive-delivery`
- **THEN** only checks from those two layers appear in the table and the exit status reflects only
  those checks

#### Scenario: Unknown layer

- **WHEN** an operator runs `just verify guardrail`
- **THEN** the command exits 2 without running any check and prints the valid layer ids

### Requirement: Host-aware execution

Each layer SHALL declare where it runs. Run on the workstation, `just verify` SHALL run server
layers on the server in one delegated call and merge their results into the same table. Run on the
server, workstation-only layers SHALL be reported as SKIP and SHALL NOT fail the run.

#### Scenario: Run from the workstation

- **WHEN** `just verify` runs on the workstation
- **THEN** cluster layers execute on the server, GitHub, `osp` and tunnel layers execute on the
  workstation, and one combined table and report are produced on the workstation

#### Scenario: Run on the server

- **WHEN** `just verify` runs on the server
- **THEN** workstation-only rows show `SKIP (workstation only)`, a footer states that the run is
  partial, and the exit status depends only on the checks that ran

### Requirement: Layers run one at a time

`just verify` SHALL run layers one at a time. On the workstation it SHALL finish every workstation
layer before the delegated server call starts, and SHALL bound that call by the sum of the server
layers' timeouts plus a fixed allowance for the sync.

#### Scenario: Tunnel layer and server layers

- **WHEN** `just verify access platform-foundation` runs on the workstation
- **THEN** the tunnel layer, including its own delegated probe deployment, completes before the
  delegated server call starts, and neither waits on the other's workstation lock

#### Scenario: Delegated call hangs

- **WHEN** the delegated server call runs longer than its bound
- **THEN** the call is stopped, every server check it had not reported shows `FAIL (timeout after
  Ns)`, and the run exits 1

### Requirement: Declared checks must report

Every check id declared in the layer registry SHALL appear in that layer's results. A declared check
that is not reported, and a layer that crashes or exceeds its timeout, SHALL be reported as FAIL. A
timed-out layer SHALL be sent SIGTERM, given a grace period, and only then killed.

#### Scenario: Silent omission

- **WHEN** a layer exits 0 but does not report the declared check
  `policy-guardrails.deny-root-container-rollout`
- **THEN** that check is shown as `FAIL (not reported)` and the run exits 1

#### Scenario: Layer timeout

- **WHEN** a layer runs longer than its declared timeout
- **THEN** its process group receives SIGTERM, then SIGKILL after the grace period if it is still
  running, its unreported checks are shown as `FAIL (timeout after Ns)`, and the remaining layers
  still run

### Requirement: Layer result protocol

The runner SHALL give each `rows` layer its own file in `VERIFY_ROWS` and SHALL read the v1 JSON
rows (`v`, `check`, `status`, `seconds`, `detail`) that the platform's shared report helper and the
layers' Python runners write there, as the `platform-foundation` capability defines them. A
malformed row SHALL be reported as a failure of that layer. Reported checks that the registry does
not declare SHALL appear in the table and count towards the result.

#### Scenario: Rows from the shared helper

- **WHEN** a `rows` layer records two checks through the shared helper
- **THEN** both appear in the table under that layer with their statuses, prefixed with the layer id

#### Scenario: Malformed row

- **WHEN** a layer appends a line that is not valid JSON or lacks `"v":1`
- **THEN** the layer shows `FAIL (bad row)` and the run exits 1

#### Scenario: Undeclared example row fails

- **WHEN** the guardrails layer reports an undeclared row `example:vulnerability-scan/denied-rollout-vulnerable` as failed
- **THEN** the row is shown under the layer and the run exits 1

### Requirement: Verification residue is swept

The registry SHALL declare, per layer, the throwaway objects that layer may create. The runner SHALL
delete leftovers matching those declarations before the layer runs and after it ends or is killed,
and SHALL report one `runner.no-residue` row.

#### Scenario: Interrupted earlier run

- **WHEN** a previous run was killed and left the namespace `falco-test` behind
- **THEN** the next run deletes it before the runtime-security layer starts and records the sweep
  in its log

#### Scenario: Clean finish

- **WHEN** `just verify` finishes, whether it passed or failed
- **THEN** no object matching a declared residue selector remains and `runner.no-residue` is PASS

### Requirement: Redacted run report

Every run SHALL write a machine-readable report and a Markdown report under
`.evidence/capstone/<UTC timestamp>-<kind>/`, link `.evidence/capstone/latest` to it, and redact
tokens, passwords, values read from Secrets, home directory paths, the local user name and the
server's host name from every detail it records.

#### Scenario: Report written

- **WHEN** a verify run completes
- **THEN** `.evidence/capstone/latest/report.json` holds one record per check (layer, check id,
  status, seconds, detail) and `report.md` beside it holds the same table that was printed

#### Scenario: Secret in check output

- **WHEN** a check detail contains a bearer token, a GitHub token, a value read from a generated
  Kubernetes Secret or a path under the operator's home directory
- **THEN** the report and the terminal show `[REDACTED]` or `~` in its place

### Requirement: Capstone rubric summary

Before the `RESULT` line, `just verify` SHALL print each capstone rubric line with its points and a
status from the checks mapped to it: PASS when every mapped check passed, FAIL when any failed, and
NOT PROVEN when any mapped check was skipped, manual or not run. Lines the catalogue marks as
presenter-judged SHALL show MANUAL with their supporting checks.

#### Scenario: Rubric without a recent proof

- **WHEN** `just verify` runs and no passing proof report exists
- **THEN** the end-to-end workflow line shows NOT PROVEN and names `just prove-capstone`, and the
  technical lines whose checks all passed show PASS with their points

#### Scenario: Presenter-judged lines

- **WHEN** the rubric summary is printed
- **THEN** the architecture and questions lines show MANUAL with the status of their supporting
  document checks

### Requirement: Proof evidence in verify

`just verify` SHALL include an `evidence` layer that reads the newest end-to-end proof report and
re-reports its golden-path, team-lifecycle and drill rows with the proof's date and commit. It SHALL
report SKIP when no proof exists or the newest is older than the configured maximum age, and FAIL
when the newest proof failed.

#### Scenario: Recent passing proof

- **WHEN** `just verify` runs two days after a passing `just prove-capstone`
- **THEN** the `drill.*`, `golden-path-run.*` and `team-lifecycle.*` rows show PASS with the proof's
  date and commit, and the end-to-end rubric line shows PASS

#### Scenario: Failed proof

- **WHEN** the newest proof report records a failed drill step
- **THEN** `evidence.latest-proof` is FAIL and names the failed check

### Requirement: Capstone items are proven by the owning layers

The registry SHALL declare the named checks of the owning layers that prove admission, runtime and
platform items (for example `policy-guardrails.deny-plain-deployment-in-production` and
`runtime-security.detect-shell-and-root`), and SHALL run the guardrails layer with Rollout
examples required, so a missing or skipped proof fails.

#### Scenario: Owner check missing

- **WHEN** the guardrails layer stops printing `deny-plain-deployment-in-production`
- **THEN** `policy-guardrails.deny-plain-deployment-in-production` shows `FAIL (not reported)` and
  the run exits 1

#### Scenario: Rollout CRD absent

- **WHEN** the Rollout CRD is missing while `just verify policy-guardrails` runs
- **THEN** the Rollout denial checks are FAIL, not SKIP

### Requirement: Delivery is verified in the dashboard and in Grafana

The `capstone` layer SHALL prove that the Rollouts dashboard API lists the demo app's production
Rollout with its status and canary strategy, and that Grafana's Prometheus data source returns that
Rollout's running pods and its `rollout_info` series.

#### Scenario: Dashboard and metrics agree

- **WHEN** the demo app's production Rollout is Healthy
- **THEN** the dashboard API reports it as Healthy with strategy Canary, and PromQL through Grafana
  returns a running-pod count equal to the Rollout's ready replicas and a `rollout_info` series for
  it with `strategy="canary"`

### Requirement: Analysis is wired to the platform metrics

The `capstone` layer SHALL prove that the `success-rate` analysis queries the platform's only
Prometheus and that the demo app's production request series carry the pod-template hash the
analysis filters on, because a missing series scores as success and never aborts a canary.

#### Scenario: Wrong Prometheus address

- **WHEN** the ClusterAnalysisTemplate's provider address differs from the observability layer's
  Prometheus URL
- **THEN** `capstone.analysis-wiring` fails and prints both addresses

#### Scenario: Series without the hash label

- **WHEN** the production `http_requests_total` series of the demo app's namespace have no
  `rollouts_pod_template_hash` label
- **THEN** `capstone.app-request-series` fails and names the scrape configuration to check

### Requirement: Demo app checks wait for the golden path

The demo-app checks SHALL report SKIP, naming `just run-golden-path`, while the demo app's Component
does not exist, and SHALL report FAIL when it exists but a check does not hold.

#### Scenario: Before the golden path

- **WHEN** `just verify capstone` runs on a platform where `osp-smoke-api` is not registered
- **THEN** its demo-app rows show SKIP with `run just run-golden-path`, and the platform rows of the
  layer still run

### Requirement: Golden-path run

`just run-golden-path` SHALL drive, in order and with each stage timed: app creation with `osp`
including green CI and a pullable image, a registration check, deployment to development, lab policy
data, promotion to staging and production, a second release, and production taking it as a canary
paused at its first step. It SHALL stop at the first failing stage.

#### Scenario: Fresh run

- **WHEN** the owner runs `just run-golden-path --confirm=yes` with no demo app yet
- **THEN** the run ends with the demo app's production Rollout paused at its first canary step,
  its background analysis running, no admission denial for it, every stage PASS with its duration,
  and exit 0

#### Scenario: CI fails

- **WHEN** the demo app's CI run concludes with a failure
- **THEN** the run stops at the create stage, prints the run URL, promotes nothing and exits 1

#### Scenario: Old argument style

- **WHEN** an operator types `just run-golden-path confirm=yes`
- **THEN** just rejects it before the run starts, and the documentation shows only `--confirm=yes`

### Requirement: Golden-path side effects are opt-in and idempotent

The golden-path run SHALL create the public demo repository only with `--confirm=yes`, SHALL reuse it
on later runs, SHALL NOT change package visibility, and SHALL NOT delete anything on GitHub.

#### Scenario: No confirmation

- **WHEN** `just run-golden-path` runs without `--confirm=yes` and the demo repository does not exist
- **THEN** it exits 2 before any GitHub write (no create, commit or topic change), having made only
  the read call that found the repository missing, and explains how to confirm

#### Scenario: Second run

- **WHEN** the demo repository already exists and carries the topic `oss-platform-app`
- **THEN** the run reuses it, ships a new release commit, and creates no other repository

### Requirement: Demo app registration matches the platform contract

After `osp app create`, the run SHALL check that the demo app's Component is in namespace
`team-payments` with type `deployment/rollout-service` and port 8080, and that its Workload carries
the identity settings, reading each value from OpenChoreo, never from constants.

#### Scenario: Wrong component type

- **WHEN** `osp` registered the demo app with type `deployment/service`
- **THEN** the registration stage fails before any promotion and prints the type it found and the
  `OSP_COMPONENT_TYPE=deployment/rollout-service` remedy

### Requirement: Identity fallbacks leave the demo repository's descriptor alone

When spike S11 takes an identity fallback, the golden path SHALL supply another key-set URL through
`OSP_APP_OIDC_JWKS_URL` and another audience through `workloadOverrides` env entries on the release
bindings, and MUST NOT write any `OIDC_*` variable to the demo repository's `workload.yaml`, whose
checks require `OIDC_AUDIENCE` to equal the app name and reject URLs.

#### Scenario: Key-set URL fallback

- **WHEN** `verify/capstone.toml` sets `oidc_jwks_url` to ThunderID's in-cluster Service URL
- **THEN** every `osp app create` call runs with `OSP_APP_OIDC_JWKS_URL` set to that URL, the
  Workload's `OIDC_JWKS_URL` equals it, and the demo repository's `workload.yaml` is unchanged

#### Scenario: Audience fallback

- **WHEN** `verify/capstone.toml` sets `oidc_audience` to the audience ThunderID issues
- **THEN** the Workload keeps `OIDC_AUDIENCE=osp-smoke-api`, the development, staging and production
  release bindings carry `OIDC_AUDIENCE` with that value as a `workloadOverrides` env entry, the
  production entry is in `releases/team-payments/osp-smoke-api/production.yaml`, and the demo
  repository's `CI.yml` run for the head commit is green

### Requirement: The server holds no GitHub credentials

Images built on GitHub SHALL reach the cluster without any GitHub credential on the server. When the
image cannot be pulled anonymously, the run SHALL stop before any development deployment and name
the package and both remedies, unless the operator chose the workstation relay.

#### Scenario: Private package

- **WHEN** the demo app's GHCR package is private and `--relay=yes` was not given
- **THEN** the run stops at the image stage with the package name, the one-time manual remedy of
  making it public and the `--relay=yes` option, no Workload points at the image, and no credential
  is written on the server

#### Scenario: Workstation relay

- **WHEN** the operator runs the golden path with `--relay=yes` and the workstation login can read
  packages
- **THEN** the workstation pulls the image with a temporary login, streams it to the server's image
  store over ssh, imports it into the cluster, and development runs the same immutable tag

#### Scenario: Relay without package scope

- **WHEN** `--relay=yes` is given and the workstation's gh login lacks `read:packages`
- **THEN** the preflight stops before any GitHub write and prints the `gh auth refresh` command that
  adds the scope

### Requirement: Lab policy data follows the guardrails data contract

The run SHALL record the release's CVE counts under the exact image reference without its digest,
so the entry judges that release only, and its coverage under the full commit SHA, by editing the
guardrails' data files and publishing them with `just apply-policies`, and SHALL prove admission
before staging.

#### Scenario: New release data

- **WHEN** the policy-data stage runs for image `ghcr.io/u-ways/osp-smoke-api:<sha>`
- **THEN** the CVE data file holds `ghcr.io/u-ways/osp-smoke-api:<sha>` with the counts from the
  scan, the coverage data file holds `<sha>`, both edits are left in the working tree with the `git`
  lines to commit them, and a server dry run of a compliant `replicas: 0` Deployment with that image
  in a production-labelled throwaway namespace is admitted

#### Scenario: Unscanned tag

- **WHEN** a workload in staging or production uses a tag of the demo app that has no recorded scan,
  such as an older release that a rollback binds
- **THEN** no entry judges it, and the vulnerability-scan policy denies it for missing scan data

#### Scenario: Image over the thresholds

- **WHEN** the scan reports a critical finding for the release image
- **THEN** the stage records the counts, the admission dry run is denied, and the run stops before
  staging with the denial message

### Requirement: Admission counts follow a stated rule

The recorded critical count SHALL be every non-excluded critical finding of the release's scan, and
the recorded high count every non-excluded high finding that has a fix, because high findings of the
base image with no fix released cannot be removed by any release. Each entry SHALL carry a comment
naming the CI run it came from and how many unfixed high findings were left out.

#### Scenario: Unfixed base-image findings

- **WHEN** the release's scan holds high findings without a fix and no critical finding
- **THEN** the entry records `critical: 0` and only the fixable high findings, and its comment names
  the CI run and the number of unfixed high findings left out

### Requirement: Promotion follows the deployment pipeline

The golden-path run SHALL move a release from development to staging to production only by changing
OpenChoreo release bindings with the platform's promotion and release commands, and SHALL NOT edit
data-plane workloads directly.

#### Scenario: Production equals staging

- **WHEN** the run promotes the demo app to production
- **THEN** the production binding references the same component release as staging, the release is
  recorded under `releases/team-payments/osp-smoke-api/`, and the production workload is an Argo
  Rollout rendered by OpenChoreo

### Requirement: Golden-path state is consistent across interfaces

The `golden-path` verify layer SHALL check, read-only, that the demo app's owning team is the same in
its repository, in OpenChoreo and in `osp app list`, that the team list in `osp team list` matches
the team namespaces OpenChoreo reports, and that the latest green CI image runs in development.

#### Scenario: Owner mismatch

- **WHEN** the OpenChoreo component's owner differs from the repository's `catalog-info.yaml` owner
- **THEN** the consistency check fails and names both values and where each was read

#### Scenario: Team missing in OpenChoreo

- **WHEN** `osp team list` shows `catalogue` but OpenChoreo has no `team-catalogue` namespace
- **THEN** `golden-path.teams-consistent` fails and names the team

### Requirement: Services enforce bearer tokens

The `capstone` layer SHALL prove the demo app's JWT validation: every route whose OpenAPI entry
declares a security requirement returns 401 without a token and with a token signed by a key outside
the identity provider's key set, and a token from the identity provider is accepted.

#### Scenario: Protected route without a token

- **WHEN** the check calls each protected route of the deployed demo app, with sample path values,
  and no Authorization header
- **THEN** every response is 401 and `capstone.rejects-anonymous` passes

#### Scenario: No route is protected

- **WHEN** the demo app's OpenAPI document declares no security requirement on any route
- **THEN** `capstone.rejects-anonymous` fails instead of passing vacuously

#### Scenario: Forged token

- **WHEN** the check signs a token with the expected issuer and audience using a freshly generated
  key that is not in the identity provider's key set
- **THEN** the protected route answers 401 and `capstone.rejects-forged-token` passes

#### Scenario: Platform token

- **WHEN** the check sends a client-credentials token from the identity provider
- **THEN** the protected route answers 200 and `capstone.accepts-platform-token` passes

### Requirement: Team lifecycle is proven end to end

`just prove-capstone` SHALL run the team-tenancy lifecycle proof between the golden path and the
drill and record its rows and timings in the proof report.

#### Scenario: Throwaway team appears, disappears and is repaired

- **WHEN** `just prove-capstone` runs on a healthy platform
- **THEN** its `team-lifecycle.*` rows show the namespace, project, access binding and group
  within 30 s of publication and a deleted, still-declared namespace restored within 30 s
- **AND** within 30 s of publishing the removal, the access binding and group are gone
  and namespace deletion has started
- **AND** the proof waits up to another 180 s for namespace NotFound and reports the
  measured time separately

### Requirement: Canary promote drill

`just drill-capstone` SHALL measure the traffic split while the canary is paused at its first step,
by the release identity in the unauthenticated health response (its build SHA, or its status when
the canary is a marked copy of the only release), and SHALL then promote it until the Rollout is
Healthy with every pod on the new release.

#### Scenario: Promote completes

- **WHEN** the drill promotes a canary paused at its first step
- **THEN** between 10% and 40% of 200 health requests, each on a new connection, came from the new
  release, and within the drill timeout the Rollout is Healthy with all ready pods on it

### Requirement: Canary manual abort drill

The drill SHALL start a canary, abort it while paused, prove that all traffic is back on the stable
release, and then return the Rollout to Healthy on the stable release.

#### Scenario: Abort returns to stable

- **WHEN** the drill aborts a paused canary
- **THEN** every sampled response comes from the stable release, the Rollout reports the abort, and
  after the stable release is bound again it is Healthy with no new canary

### Requirement: Canary automatic abort drill

The drill SHALL start a canary that fails every second eligible request, send authenticated traffic
to a protected route in production, and pass only when the background analysis fails and the Rollout
aborts without any abort command from the drill.

#### Scenario: Injected errors

- **WHEN** the canary has `FAULT_EVERY=2` while about 10 authenticated requests per second flow to
  production
- **THEN** within 5 minutes an AnalysisRun for the canary ends Failed, the Rollout aborts on its
  own, all traffic returns to the stable release, and the drill records the time to abort

#### Scenario: Anonymous load would prove nothing

- **WHEN** the drill cannot obtain a token from the identity provider
- **THEN** the automatic abort step fails with that reason before starting the faulty canary

### Requirement: Drills restore a known-good state

The drill SHALL, whether it passes, fails or is interrupted, remove every override it applied and
leave production Healthy on the release recorded in `releases/`, with overrides equal to the
start-of-run snapshot, and only then exit.

#### Scenario: Failure mid-drill

- **WHEN** the drill fails at the split measurement while the recorded release is the paused canary
- **THEN** the drill promotes that canary fully, waits for Healthy on the recorded release, and
  exits non-zero naming the failed check

#### Scenario: Interrupted during the automatic abort

- **WHEN** the operator presses Ctrl+C while the faulty canary runs
- **THEN** the drill removes the fault override, binds the recorded release, retries or promotes as
  the Rollout's state requires, waits for Healthy, and exits 130

### Requirement: Capstone evidence matrix

`docs/capstone.md` SHALL map every capstone README requirement, Minimum Viable Capstone item,
requirement area, rubric line with its points, success-checklist item, expected output, module row
and closed gap to the code that implements it, the command and check id that prove it, and the
expected output.

#### Scenario: Reader follows a requirement

- **WHEN** a reader looks up the item "production requires an Argo Rollout"
- **THEN** its row names the policy's path in the repository, `just verify policy-guardrails` with
  check `policy-guardrails.deny-plain-deployment-in-production`, and the expected denial message

### Requirement: Evidence matrix cannot drift

The matrix SHALL be generated from the proof catalogue, and `just check` SHALL fail when the
generated matrix differs from the committed one, a required item is missing, a check id is not
declared in the layer registry, a referenced code path does not exist, a referenced recipe is not in
the justfile, or the rubric totals are not 50, 30 and 20.

#### Scenario: Removed check

- **WHEN** a check id referenced by the catalogue is removed from the layer registry
- **THEN** `just check` fails and names the catalogue item and the missing check id

#### Scenario: Dropped module row

- **WHEN** the catalogue loses the item `MOD-M6`
- **THEN** `just check` fails and names the missing required id

#### Scenario: Seeded row keeps its id

- **WHEN** the catalogue renames `M8-3`, an id that the repository's capstone coverage document was seeded with
- **THEN** `just check` fails and names `M8-3` as a missing required id

### Requirement: Evidence snapshot

`just record-evidence` SHALL write a sanitised summary of the latest complete proof run (date,
commit, pinned versions, the check table, stage durations and the rubric summary) to
`docs/evidence/`, SHALL refuse a run that was partial or failed, and SHALL refuse output that still
holds a home path, the user name, the server's host name or a token pattern.

#### Scenario: Partial run

- **WHEN** the latest run skipped the golden path or had a failure
- **THEN** `just record-evidence` exits 1, names the missing or failed parts and writes nothing

#### Scenario: Leaked path

- **WHEN** a check detail in the proof report contains the operator's home directory
- **THEN** the written summary shows `~` in its place, and the self-check passes

### Requirement: Ten-minute demo script

`docs/demo-script.md` SHALL give a timed script of at most ten minutes in which every live step is a
`just run-demo <step>` command with a fallback, including a team lifecycle step, plus a prep
checklist for the 30 minutes before.

#### Scenario: Script and recipes agree

- **WHEN** `just check` runs
- **THEN** it fails if a step named in the script is not listed by `just run-demo`, if a live step
  has no fallback, or if the step timings add up to more than 600 seconds

### Requirement: Interactive demo steps keep their terminal

`just run-demo` SHALL start interactive steps, such as the Falco shell, with the operator's terminal
attached and its output not captured, so the delegated command gets a pseudo-terminal.

#### Scenario: Falco step

- **WHEN** the presenter runs `just run-demo falco` in a terminal
- **THEN** the remote shell runs with a TTY and, after it exits, the shell alert for that pod is printed

### Requirement: Demo preparation

`just prepare-demo` SHALL bring production to the demo's start state, check the portal,
Grafana, Rollouts dashboard and application gateway through their tunnels, run the fast
verify layers and print what is not ready. The script SHALL cover the local Teams
companion and the observer's preflight separately.

#### Scenario: Tunnel not open

- **WHEN** the Grafana tunnel is not open at prep time
- **THEN** the output marks Grafana as not ready, prints the command that opens it, and exits 1

### Requirement: Retrospective

`docs/retrospective.md` SHALL record what went well, what we would change and the next steps (at
least GitOps, admission data fed from scanner output and the OpenChoreo build plane), with every
"went well" and "would change" item linked to its evidence, and SHALL answer the six capstone
discussion questions in this platform's terms.

#### Scenario: Unsupported claim

- **WHEN** `just check` finds a retrospective bullet under "Went well" or "Would change" without a
  link to a check, a file, an ADR or a pull request
- **THEN** it fails and names the bullet

#### Scenario: Missing next step or question

- **WHEN** the retrospective lacks the GitOps next step or one of the six discussion questions
- **THEN** `just check` fails and names what is missing

### Requirement: As-built masterplan

`docs/masterplan.drawio` SHALL show the platform as built: each roadmap change with its final status,
the components with their pinned versions and recorded deviations, and a page for the capstone proof
flow. Its exported images and stamp SHALL match the source, and the source SHALL be well formed.

#### Scenario: Diagram edited without export

- **WHEN** `docs/masterplan.drawio` changes but the stamp and images were not regenerated
- **THEN** `just check` fails and names `just export-diagrams`

#### Scenario: One page exported twice

- **WHEN** two exported page images are byte-identical, or the number of images differs from the
  number of pages
- **THEN** `just check` fails and names the pages

#### Scenario: Dangling edge

- **WHEN** an edge in the diagram names a source or target cell that does not exist
- **THEN** `just check` fails and names the page and the edge id

#### Scenario: Stale version or missing change

- **WHEN** a version pinned in `versions.env` for a drawn component is not on the platform page, or
  an OpenSpec change id is not on the roadmap page
- **THEN** `just check` fails and names the missing label and its page

### Requirement: Reproducible end-to-end proof

`just prove-capstone` SHALL run, into one report, the platform verify layers, the golden path, the
team lifecycle proof, the drill and a full verify. A failing phase SHALL stop the later proof phases,
and the final verify SHALL still run. With `--rebuild=yes --confirm=yes` it SHALL first tear the
platform down and bring it up again.

#### Scenario: Proof from an empty cluster

- **WHEN** the owner runs `just prove-capstone --rebuild=yes --confirm=yes` from the workstation
- **THEN** the platform is recreated, the workstation logs in again with the new automation
  credentials, the phases run in order, and one report records every check, every stage duration
  and the total time, ending in a `RESULT: PASS` line

#### Scenario: First phase on a fresh platform

- **WHEN** the first phase runs before the demo app exists
- **THEN** it runs only the platform layers, so the demo-app checks do not fail the proof before
  the golden path has created the app

### Requirement: A guided team lifecycle from both clients

`just run-demo teams` SHALL guide portal creation and confirmed deletion of Demo Orbit
from the workstation. A separate `just run-demo teams cli` rehearsal SHALL follow both CLI
writes in a fresh session. Neither walkthrough SHALL change a seeded team or hold the server
lock while waiting. The established automated controller drift proof SHALL remain in place.

#### Scenario: Before submission

- **WHEN** the presenter starts the walkthrough
- **THEN** it checks `osp doctor`, `just verify-teams`, a clean worktree, the target, revision,
  original team identities and source hash and stops if the reviewed name is occupied

#### Scenario: Observe the complete transition

- **WHEN** a rehearsal succeeds
- **THEN** redacted evidence identifies the submitting client, target, revision, hashes,
  post-publication controller passes, labelled namespace UID, cells and user and controller times
- **AND** it shows the namespace, project, access and group within 30 s, three ready cells within
  120 s, revocation and removal started within 30 s and absence within another 180 s
- **AND** closing checks prove original teams and hash, unchanged unrelated resources, a clean
  worktree and `just verify-teams` agreement

#### Scenario: Incomplete cleanup

- **WHEN** observations are stale, incomplete or late or a namespace is still terminating
- **THEN** the step cannot pass, the presenter sees what remains outstanding and the script
  provides a fallback within the 600 s budget

### Requirement: Client evidence stays attributable

`just verify` SHALL only read the latest client rehearsal evidence. The evidence layer
and catalogue SHALL identify each client separately and leave browser navigation and
visual parity as manual checks. A pair of successful recordings MUST show the same lab
target in different sessions with distinct namespace UIDs.

#### Scenario: Separate rehearsals on different clusters

- **WHEN** the two current recordings refer to different lab targets
- **THEN** the evidence layer cannot pass both client checks

#### Scenario: No current recording

- **WHEN** a client has no recording or its recording is too old
- **THEN** that client's row is skipped, and a controller drift proof cannot satisfy it

#### Scenario: Failed rehearsal

- **WHEN** the latest rehearsal failed, or its required observations are missing
- **THEN** the corresponding evidence row fails without changing the platform
