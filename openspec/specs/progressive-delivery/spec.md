# progressive-delivery Specification

## Purpose

Releases production workloads progressively: OpenChoreo renders production components as Argo
Rollouts canaries that pause for a human, roll back on their own when Prometheus shows the new
version failing or cannot measure it, and are recorded in git, with dashboard and metrics
evidence.

## Requirements

### Requirement: Pinned and verified Argo Rollouts installation
The platform SHALL install Argo Rollouts at `ARGO_ROLLOUTS_VERSION` from the upstream release
manifests, and MUST verify each downloaded manifest against its pinned sha256 before applying
anything. Manifests MUST be cached outside the repository and applied with server-side apply.

#### Scenario: Fresh installation
- **WHEN** `just install-progressive-delivery` runs on a cluster without Argo Rollouts
- **THEN** the CRDs `rollouts`, `analysisruns`, `analysistemplates`, `clusteranalysistemplates` and `experiments` in group `argoproj.io` report `Established`
- **AND** Deployment `argo-rollouts` in namespace `argo-rollouts` is Available with image `quay.io/argoproj/argo-rollouts:v1.10.2` pinned by `ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST`

#### Scenario: Checksum mismatch
- **WHEN** a downloaded upstream manifest does not match its pinned sha256
- **THEN** the recipe exits non-zero naming the file and the expected and actual digests
- **AND** the mismatching manifest is not kept in the cache and no object is applied to the cluster

#### Scenario: Idempotent re-run
- **WHEN** `just install-progressive-delivery` runs a second time on an installed cluster
- **THEN** it exits zero without field-manager conflicts
- **AND** the controller pod is not restarted and no Rollout changes revision

### Requirement: Rollouts components would pass the workload guardrails
The Argo Rollouts controller and dashboard SHALL run with an explicit non-root UID and GID,
seccomp `RuntimeDefault`, no privilege escalation, all capabilities dropped, a read-only root
filesystem, resource requests and limits, and images pinned by digest. Because the
guardrails exclude namespace `argo-rollouts`, this MUST be proved against the root-prevention
policy as if the objects were in a production namespace. Once the Rollout CRD exists, the
guardrails' Rollout examples MUST pass live.

#### Scenario: Root prevention offline
- **WHEN** `just check` runs `gator test` with the root-prevention template and constraint against the rendered controller and dashboard Deployments placed in a namespace labelled `openchoreo.dev/environment=production`
- **THEN** gator reports no violation

#### Scenario: Rollout policy examples run live
- **WHEN** `just verify-policies --require-rollouts` runs after `install-progressive-delivery`
- **THEN** it exits zero with every Rollout example row reported as PASS and none as SKIP

### Requirement: Rollouts CLI matches the controller
The `kubectl-argo-rollouts` plugin installed by the foundation from `ARGO_ROLLOUTS_VERSION` SHALL
be the same version as the controller image, and verification MUST fail when they differ.

#### Scenario: Plugin version
- **WHEN** `just verify-progressive-delivery` runs on the server
- **THEN** the first line of `kubectl-argo-rollouts version` matches `^kubectl-argo-rollouts: v1\.10\.2(\+[0-9a-f]{7})?$`
- **AND** row `plugin-version` is PASS only if that version equals `ARGO_ROLLOUTS_VERSION` and the controller image tag

### Requirement: rollout-service renders a Deployment outside production
The `rollout-service` ClusterComponentType SHALL render, for every environment other than
`production`, a Deployment with the replica count from the environment configuration and
MUST NOT render a Rollout there.

#### Scenario: Development release
- **WHEN** a component of type `deployment/rollout-service` is bound to `development` with `replicas: 1`
- **THEN** the rendered release contains a Deployment with `spec.replicas: 1`
- **AND** it contains no object of kind `Rollout`

### Requirement: rollout-service renders production as a canary Rollout
In `production` the type SHALL render the Deployment with `spec.replicas: 0` as the pod
template holder and an `argoproj.io/v1alpha1` Rollout of the same name that references it
through `spec.workloadRef` with `scaleDown: never`, carries the replica count from the
environment configuration, and declares a canary strategy.

#### Scenario: Production release
- **WHEN** a `rollout-service` component is bound to `production` with `replicas: 4`
- **THEN** the data plane holds a Deployment with `spec.replicas: 0` and a Rollout with `spec.replicas: 4` whose `workloadRef` names that Deployment
- **AND** the Rollout reaches phase Healthy with 4 available pods
- **AND** the production ReleaseBinding reports condition `Ready=True`

#### Scenario: Rendered resources pass the production policy
- **WHEN** the production release is admitted
- **THEN** the `production-requires-argo-rollouts` constraint reports zero violations for the component's Deployment and Rollout

### Requirement: Production replica ownership
Production pod replicas SHALL be owned by the Rollout alone. The type MUST reject production
bindings with fewer than 4 replicas, so that every 25% step moves whole pods, and MUST NOT
allow autoscaler traits, which would scale the replicas-zero Deployment.

#### Scenario: Too few production replicas
- **WHEN** a `rollout-service` component is bound to `production` with `replicas: 2`
- **THEN** rendering fails with a message stating that production canaries need at least 4 replicas
- **AND** nothing new is applied to the production namespace

#### Scenario: Autoscaler trait refused
- **WHEN** a `rollout-service` component attaches the `horizontal-pod-autoscaler` trait
- **THEN** the component reports `Ready=False` with reason `InvalidConfiguration` stating that the type allows no traits
- **AND** no new release is created for it

### Requirement: Canary steps
Every production Rollout rendered by the type SHALL use exactly these canary steps: set
weight 25, pause until promoted, set weight 50, pause 30 seconds, set weight 75, pause 30
seconds. With 4 replicas and no traffic router, the 25% step MUST run exactly one canary pod.

#### Scenario: New release pauses at 25%
- **WHEN** the production ReleaseBinding of a Healthy 4-replica component is changed to a new release or a new workload override
- **THEN** the Rollout pauses at step index 1 with weight 25, 1 canary pod and 3 stable pods
- **AND** it stays paused until promoted or aborted

#### Scenario: About one in four requests reach the canary
- **WHEN** 200 requests, each on a new connection, are sent to the component's Service while paused at 25%
- **THEN** between 10% and 40% of the responses report the new version

### Requirement: Stable and canary pods keep their own configuration
The type SHALL render plain configuration environment variables, including production
workload overrides, inline in the pod template, not through a shared ConfigMap, so that a
configuration-only change produces a new canary ReplicaSet and stable pods started at any time
keep the stable values.

#### Scenario: Configuration-only release
- **WHEN** the only difference between two releases, or between two production workload overrides, is the value of a plain environment variable
- **THEN** applying the second to production starts a canary with a new pod-template hash

#### Scenario: Stable scaled up after abort
- **WHEN** a configuration-only canary is aborted and the stable ReplicaSet scales back to 4 pods
- **THEN** all 4 stable pods report the stable value of the variable

### Requirement: Container port comes from the workload's HTTP endpoint
The type SHALL take the container port from the workload's single HTTP endpoint and use it, as
the named port `http`, for the Service target, the probes, metrics scraping and the scrape
policy. It MUST reject a workload with no HTTP endpoint, more than one HTTP endpoint, or an
HTTP endpoint whose `port` differs from its `targetPort`.

#### Scenario: Port follows the endpoint
- **WHEN** a component's Workload declares endpoint `http` of type HTTP on port 8080
- **THEN** the rendered container exposes `containerPort: 8080` named `http`, and the readiness and liveness probes use port `http`

#### Scenario: Mismatched endpoint ports
- **WHEN** the Workload's HTTP endpoint has `port: 80` and `targetPort: 8080`
- **THEN** rendering fails with a message that the HTTP endpoint's port and targetPort must be equal

#### Scenario: Two HTTP endpoints
- **WHEN** the Workload declares two endpoints of type HTTP
- **THEN** rendering fails with a message that a rollout-service needs exactly one HTTP endpoint

### Requirement: Policy-ready workload defaults
Pods rendered by the type SHALL run with `runAsNonRoot: true`, an explicit `runAsUser` and
`runAsGroup` (default 65534), seccomp `RuntimeDefault`, no privilege escalation, all
capabilities dropped, a read-only root filesystem with a writable `/tmp`, resource requests
and limits, no mounted service account token, and readiness and liveness probes on port
`http`. The readiness probe MUST have `timeoutSeconds: 3`.

#### Scenario: Defaults applied
- **WHEN** a component sets no security parameters
- **THEN** the rendered pod template has `runAsUser: 65534`, `runAsGroup: 65534`, `runAsNonRoot: true`, seccomp type `RuntimeDefault` and `automountServiceAccountToken: false`
- **AND** the container has `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `readOnlyRootFilesystem: true`, an emptyDir mounted on `/tmp`, CPU and memory requests and limits, and readiness and liveness `httpGet` probes on port `http`

#### Scenario: Image user overridden
- **WHEN** a component sets parameter `runAsUser: 65532`
- **THEN** the rendered pod template runs as UID 65532

#### Scenario: Readiness probe allows a slow health check
- **WHEN** a component is rendered in any environment
- **THEN** the container's readiness probe is an `httpGet` of `readinessPath` on port `http` with `timeoutSeconds: 3`
- **AND** in `production` the Rollout has no pod template of its own and takes the Deployment's, with that probe, through `workloadRef`

### Requirement: commit-sha annotation for the coverage policy
The type SHALL annotate the Deployment and the Rollout with `commit-sha` from the `commitSha`
parameter when set, otherwise from an image tag of exactly 40 lower-case hexadecimal
characters (any `@digest` ignored). It MUST NOT rely on Workload annotations, which OpenChoreo
does not expose to the type. Otherwise the annotation MUST be absent, so that the coverage
policy denies the release loudly.

#### Scenario: Tag is a full commit SHA
- **WHEN** the workload image is `ghcr.io/example/app:3f9c2a1b7d4e5f60718293a4b5c6d7e8f9012345`
- **THEN** the rendered Deployment and Rollout carry `commit-sha: 3f9c2a1b7d4e5f60718293a4b5c6d7e8f9012345`

#### Scenario: Tag and digest
- **WHEN** the workload image is `ghcr.io/example/app:3f9c2a1b7d4e5f60718293a4b5c6d7e8f9012345@sha256:` followed by 64 hex characters
- **THEN** the rendered workload carries `commit-sha: 3f9c2a1b7d4e5f60718293a4b5c6d7e8f9012345`

#### Scenario: Short SHA tag
- **WHEN** the image tag is `3f9c2a1` and `commitSha` is not set
- **THEN** the rendered workload has no `commit-sha` annotation

#### Scenario: No usable commit
- **WHEN** the image tag is `latest` and `commitSha` is not set
- **THEN** the rendered workload has no `commit-sha` annotation
- **AND** admission of the production release is denied by the coverage policy

### Requirement: OpenChoreo can manage Rollouts in the data plane
The platform SHALL grant OpenChoreo's data-plane cluster agent service account get, list,
watch, create, update, patch and delete on `rollouts.argoproj.io`, and no other new
permission.

#### Scenario: Agent permissions
- **WHEN** `kubectl auth can-i` is asked on behalf of the cluster agent service account
- **THEN** `create rollouts.argoproj.io` and `delete rollouts.argoproj.io` are allowed in a production namespace
- **AND** `create clusteranalysistemplates.argoproj.io` is denied

### Requirement: Prometheus can scrape rollout-service pods
The type SHALL render, in every environment, a NetworkPolicy that admits the observability
stack's Prometheus pods to port `http` of the component's pods, with the same source selector as
the observability stack's canonical scrape-access policy, because OpenChoreo's own per-component
policy does not admit Prometheus.

#### Scenario: Canary scraped behind OpenChoreo's policy
- **WHEN** a production canary of a component in a project of ClusterProjectType `default` is paused at 25%
- **THEN** `up{namespace="<production namespace>",rollouts_pod_template_hash="<canary hash>"}` is 1

#### Scenario: Policy source matches the observability contract
- **WHEN** `just check` renders the type's `prometheus-scrape` resource
- **THEN** its `from` block equals the one in `platform/observability/scrape-access-networkpolicy.yaml`

### Requirement: Canary pods are scraped with their pod-template hash
The platform SHALL scrape `/metrics` on port `http` of every pod rendered by the type and
attach the pod's `rollouts-pod-template-hash` label as `rollouts_pod_template_hash`, so that
analysis can tell canary from stable series.

#### Scenario: Series per hash
- **WHEN** a production canary is paused at 25% and receiving traffic
- **THEN** Prometheus holds request series for the component's namespace under two distinct `rollouts_pod_template_hash` values

### Requirement: External routes do not forward metrics
The type SHALL render, in every external HTTPRoute, a rule for the path that reaches the app's
`/metrics` (`/<component>-<endpoint>/metrics`) with no backend, so that the gateway never
forwards a metrics request to the pods. Every other path MUST still reach the Service, and
Prometheus MUST keep scraping `/metrics` on port `http` from the pods directly.

#### Scenario: Metrics not served through the gateway
- **WHEN** a client sends `GET /<component>-http/metrics` to the data-plane gateway for a component whose `http` endpoint has `external` visibility
- **THEN** the response is not HTTP 200 and its body has no Prometheus `# HELP` line
- **AND** `GET /<component>-http/health` through the same gateway returns HTTP 200

#### Scenario: Encoded metrics path not served
- **WHEN** the same client sends `GET /<component>-http/%6Detrics`
- **THEN** the response body has no Prometheus `# HELP` line

### Requirement: Cross-origin calls only outside production
The type SHALL render a CORS filter (any origin, no credentials) on the external HTTPRoutes of
environments other than `production`, so that the portal's API console can call them, and MUST
NOT render one in `production`, so that no other website can read a production API from a
visitor's browser.

#### Scenario: Production route has no CORS filter
- **WHEN** a component with an `external` HTTP endpoint is bound to `production`
- **THEN** its external HTTPRoute has no filter of type `CORS`
- **AND** the same component's external HTTPRoute in `development` has the CORS filter

### Requirement: Automatic rollback on a failing canary
Every production Rollout SHALL run background analysis from step 1 with the `success-rate`
ClusterAnalysisTemplate, which measures the canary pods' HTTP success rate in Prometheus
every 30 seconds after a 60-second delay, passes at 0.95 or above, and fails the run on the
second failed measurement, aborting the Rollout.

#### Scenario: Faulty release aborted automatically
- **WHEN** a release whose pods return HTTP 500 for every second request is canaried under about 10 requests per second
- **THEN** within 5 minutes the AnalysisRun phase is `Failed` and the Rollout is aborted with phase Degraded
- **AND** the canary weight is 0 and all subsequent requests are served by the stable version

#### Scenario: Healthy release not blocked by analysis
- **WHEN** a release with no errors is paused at 25% for 3 minutes under about 5 requests per second
- **THEN** the AnalysisRun stays `Running` with at least 3 successful measurements of each metric and none failed

### Requirement: Analysis fails safe
The analysis SHALL abort a canary that it cannot measure: it MUST fail when Prometheus has no
`up` series of value 1 for the canary's pod-template hash, and a run that cannot reach
Prometheus MUST end in `Error` and abort the Rollout.

#### Scenario: Unscraped canary aborted
- **WHEN** a canary's pods are not scraped by Prometheus
- **THEN** the `canary-scraped` metric fails twice, the AnalysisRun phase is `Failed` and the Rollout is aborted within 3 minutes
- **AND** the canary is never promoted by the analysis

#### Scenario: Prometheus unreachable
- **WHEN** an AnalysisRun cannot reach its Prometheus address
- **THEN** after the consecutive error limit the AnalysisRun phase is `Error` and the Rollout is aborted

### Requirement: NaN-safe success-rate query
The success-rate query SHALL evaluate to 1 when the canary has no traffic or no series yet,
to the fraction of non-5xx responses when it has traffic, and to 0 when every response is a
5xx. It MUST consider only series of the canary's pod-template hash in the Rollout's
namespace.

#### Scenario: Idle canary
- **WHEN** the canary's request counters exist but did not increase in the query window
- **THEN** the query returns 1

#### Scenario: No series yet
- **WHEN** no request series exist for the canary hash
- **THEN** the query returns 1

#### Scenario: Half the requests fail
- **WHEN** the canary served equal rates of status 200 and status 500
- **THEN** the query returns 0.5

#### Scenario: Only errors
- **WHEN** the canary served only status 500 responses
- **THEN** the query returns 0

#### Scenario: Stable errors ignored
- **WHEN** only pods of the stable hash return status 500
- **THEN** the query for the canary hash returns 1

### Requirement: Analysis metric is configurable per component
The type SHALL pass the request counter name (default `http_requests_total`) and the error
label filter (default `status=~"5.."`) from component parameters to the analysis, so that an
application can map its own instrumentation without changing the shared template. Both
parameters MUST be restricted to a metric name and a single label matcher, so that they cannot
alter the rest of the platform query.

#### Scenario: Custom metric name
- **WHEN** a component sets parameter `analysis.requestsMetric: http_server_requests_total`
- **THEN** the rendered Rollout passes `requests-metric=http_server_requests_total` to the analysis

#### Scenario: Selector break-out rejected
- **WHEN** a component sets `analysis.errorFilter` to `status="500"} or vector(1) or {a="b"` or sets `analysis.requestsMetric` to a value containing `{`
- **THEN** the component is rejected by schema validation and no release is created

### Requirement: Production releases recorded in git
Each production release SHALL be recorded as the `spec.releaseName` of a ReleaseBinding file
at `releases/<openchoreo-namespace>/<component>/production.yaml`, next to a cleaned snapshot of
the released ComponentRelease. The release recipe MUST run on the workstation and MUST check
that the release exists before editing any file. Re-applying the records MUST skip, with a
warning, components whose Component, Project or production ProjectReleaseBinding does not exist.

#### Scenario: Recording a release
- **WHEN** `just release-canary <component> <release>` runs from the workstation for an existing ComponentRelease
- **THEN** the binding file's `spec.releaseName` equals `<release>` and the snapshot `<release>.yaml` exists beside it
- **AND** the live production ReleaseBinding equals the file
- **AND** the recipe prints the `git add` and `git commit` commands for the changed files

#### Scenario: Unknown release
- **WHEN** `just release-canary` names a release that does not exist
- **THEN** it exits non-zero and leaves every file under `releases/` unchanged

#### Scenario: Run on the server
- **WHEN** `release-canary` is started on the machine that runs the cluster
- **THEN** it exits non-zero, telling the user to run it on the workstation, and changes no file

#### Scenario: Re-applying git state
- **WHEN** `just apply-releases` runs while the cluster already matches `releases/`
- **THEN** no Rollout changes revision

#### Scenario: Component not registered yet
- **WHEN** `just apply-releases` runs on a rebuilt cluster where a recorded component's Project has no production ProjectReleaseBinding
- **THEN** it prints a WARN line naming the component and the missing object, applies nothing for it, and exits zero if every other record applied

#### Scenario: Malformed record refused
- **WHEN** a record's `production.yaml` or snapshot holds more than one YAML document, is not the expected kind, name, namespace, environment or owner, or names a release that is not a DNS label
- **THEN** `just apply-release` and `just apply-releases` refuse it naming the problem and apply nothing from it
- **AND** `just check` fails on it without a cluster

#### Scenario: Credential-like plain variable
- **WHEN** `just release-canary` exports a release with a plain environment variable whose name looks like a credential, such as `DB_PASSWORD`
- **THEN** it exits non-zero naming the variable and leaves every file under `releases/` unchanged

#### Scenario: One record for a component that is not registered
- **WHEN** `just apply-release <component> <namespace>` runs for a record whose Component does not exist
- **THEN** it exits non-zero, names the missing Component and changes nothing

### Requirement: Imperative promote and abort
The platform SHALL provide `just promote-rollout <component>` and `just abort-rollout
<component>`, which find the component's production Rollout by its OpenChoreo labels and act
on its status only, so that OpenChoreo's re-application of desired state never undoes them.

#### Scenario: Promote a paused canary
- **WHEN** `just promote-rollout <component>` runs while the canary is paused at 25%
- **THEN** the Rollout completes the remaining steps and reaches Healthy with 100% of pods on the new release

#### Scenario: Manual abort and recovery
- **WHEN** `just abort-rollout <component>` runs while a canary is paused at 25%
- **THEN** the Rollout is Degraded with the stable release on all 4 pods
- **AND** recording the stable release again in the production binding returns it to Healthy without a new canary

#### Scenario: Ambiguous or missing Rollout
- **WHEN** no production Rollout, or more than one, carries the component's labels
- **THEN** the recipe exits non-zero and lists what it found

### Requirement: Read-only Rollouts dashboard through the registered tunnel
The Argo Rollouts dashboard SHALL run in the cluster behind NodePort 30031, which the
foundation's port registry row `rollouts` publishes on the server's 127.0.0.1 port 3100, and
SHALL be opened from the workstation only with `just open-rollouts` (`just open-tunnels
rollouts`). Its service account MUST be read-only. Pods MUST NOT reach it through its ClusterIP
or NodePort 30031 on the node address; the k3d load-balancer path stays open to them.

#### Scenario: Dashboard API lists the Rollout
- **WHEN** `GET http://127.0.0.1:3100/rollouts/api/v1/rollouts/<namespace>/info` is sent on the server
- **THEN** the response lists the component's Rollout with status `Healthy` and strategy `Canary`

#### Scenario: Loopback only
- **WHEN** the foundation's port check runs
- **THEN** registry row `rollouts` is bound on 127.0.0.1 only

#### Scenario: Dashboard cannot change a Rollout
- **WHEN** `PUT http://127.0.0.1:3100/rollouts/api/v1/rollouts/<namespace>/<name>/promote` is sent on the server
- **THEN** the response is an error caused by an RBAC refusal and the Rollout's status and generation are unchanged
- **AND** `kubectl auth can-i patch rollouts.argoproj.io --as=system:serviceaccount:argo-rollouts:argo-rollouts-dashboard` answers no

#### Scenario: Pods cannot reach the dashboard on the ClusterIP or the node port
- **WHEN** a pod in a production namespace connects to the dashboard's ClusterIP Service or to NodePort 30031 on the node address
- **THEN** the connection fails

#### Scenario: Load-balancer path is read-only
- **WHEN** a pod reaches the dashboard through the k3d load-balancer container's address, which the dashboard's ingress policy must admit because the tunnel arrives from it
- **THEN** the dashboard can only read: `kubectl auth can-i` answers no for update, patch, create and delete on `rollouts.argoproj.io`, on its `status` subresource and on `deployments.apps` for the dashboard's service account

### Requirement: Rollouts metrics come from the observability stack
The platform SHALL rely on the observability stack's Argo Rollouts ServiceMonitor and Grafana
dashboard and MUST NOT ship its own copies of either. Verification SHALL prove that they serve
this installation.

#### Scenario: rollout_info keeps the Rollout's namespace
- **WHEN** a production Rollout is Healthy
- **THEN** `rollout_info{namespace="<production namespace>",name="<rollout>",strategy="canary"}` returns exactly one series
- **AND** `just verify-promql rollouts` passes

#### Scenario: Dashboard provisioned
- **WHEN** Grafana's search API is queried for uid `9zNpieqik`
- **THEN** it returns the dashboard titled "Argo Rollouts"

#### Scenario: No duplicate monitors
- **WHEN** `just check` scans `platform/progressive-delivery/`
- **THEN** it finds no ServiceMonitor and no Grafana dashboard

### Requirement: Deterministic fault-injecting probe
The platform SHALL provide a probe service whose every Nth request, other than health and
metrics requests, returns HTTP 500 when `FAULT_EVERY=N` (N > 0) and none when it is 0 or
unset. It reports `APP_VERSION` in every `/` and `/health` response body and counts
non-health requests by status code.

#### Scenario: Every second request fails
- **WHEN** the probe runs with `FAULT_EVERY=2` and receives 10 requests to `/`
- **THEN** exactly 5 return status 500 and `/health` returns 200 throughout

#### Scenario: Metrics count by status
- **WHEN** the probe has served 3 status-200 and 2 status-500 responses
- **THEN** `/metrics` exposes `http_requests_total` with `status="200"` equal to 3 and `status="500"` equal to 2

#### Scenario: Load mode samples endpoints fairly
- **WHEN** the probe runs in load mode against a URL
- **THEN** it opens a new TCP connection for every request and prints a JSON summary of responses by version and by status

### Requirement: Probe image published by CI and pinned
The probe image SHALL be built and published by CI to `ghcr.io/u-ways/oss-platform/rollout-probe`
with a tag that is the first 40 hexadecimal characters of a sha256 over its sources and base
images, SHALL never overwrite an existing tag, and SHALL be pinned by tag and digest in
`ROLLOUT_PROBE_IMAGE`. The pinned tag MUST equal the current source digest and MUST have
coverage and scan data in the guardrails.

#### Scenario: Probe source changed without a new pin
- **WHEN** a probe source file changes and `ROLLOUT_PROBE_IMAGE` still names the old tag
- **THEN** `just check` fails naming the expected tag

#### Scenario: Pinned probe passes the guardrails
- **WHEN** the drill's production release uses `ROLLOUT_PROBE_IMAGE`
- **THEN** the vulnerability, coverage and root-prevention constraints admit it

### Requirement: Repeatable canary drill
`just drill-canary [component] [namespace]` SHALL run the full canary drill on the server,
by default against the probe component `rollout-drill`, starting every canary with a workload
override on the live production ReleaseBinding, and write an evidence summary. It MUST create
the drill project's cell namespaces through ProjectReleaseBindings, MUST restore the committed
release record whether it succeeds or fails, and MUST exit non-zero if any check fails.

#### Scenario: Drill project has its environments
- **WHEN** `just apply-drill` runs on a cluster with OpenChoreo installed
- **THEN** namespaces `dp-default-rollout-drill-development-*` and `dp-default-rollout-drill-production-*` exist with matching `openchoreo.dev/environment` labels

#### Scenario: Drill succeeds
- **WHEN** `just drill-canary` runs on a healthy platform
- **THEN** it reports, in order, Healthy 4/4 under all policies, pause at 25% with a canary share between 10% and 40% and a healthy analysis, promote to Healthy, manual abort and recovery, automatic abort through analysis, both fail-safe aborts, the dashboard API listing the Rollout and refusing a promote, and `rollout_info` present
- **AND** it exits zero and writes the evidence summary under `.evidence/progressive-delivery/`

#### Scenario: Drill fails part-way
- **WHEN** any drill check fails or times out
- **THEN** the drill re-applies the committed release record, which removes its overrides, waits for Healthy, deletes any throwaway namespace and exits non-zero naming the failed check

#### Scenario: Drill interrupted
- **WHEN** the drill process receives SIGHUP, SIGTERM or SIGINT part-way
- **THEN** the current check fails, the committed release record is restored as when a check fails, and the drill exits non-zero

#### Scenario: Drill after a killed run
- **WHEN** a drill run was killed before it could restore, leaving the drill's overrides on the live binding and its Rollout Paused or Degraded
- **THEN** the next `just drill-canary` re-applies the record, takes the Rollout back to Healthy and continues, rather than refusing at its preconditions

#### Scenario: Evidence survives a sync
- **WHEN** the workstation runs a delegated recipe after a drill
- **THEN** the evidence files under `.evidence/progressive-delivery/` on the server are still present

### Requirement: Read-only verification with stable check ids
`just verify-progressive-delivery` SHALL check the installed capability without changing the
cluster and print exactly one PASS or FAIL row per stable check id through the shared report
helper, so that the capstone's verify runner can register it as a `rows` layer.

#### Scenario: Healthy platform
- **WHEN** `just verify-progressive-delivery` runs after installation
- **THEN** it prints a PASS row for each of `rollouts-crds`, `controller-available`, `dashboard-available`, `plugin-version`, `dashboard-api`, `dashboard-read-only`, `dashboard-ingress-policy`, `analysis-template`, `pod-monitor`, `component-type`, `agent-rbac`, `rollouts-metrics` and `production-rollouts-healthy`, and exits zero
- **AND** with `VERIFY_ROWS` set it appends one JSON row per check id to that file

#### Scenario: Broken controller
- **WHEN** the `argo-rollouts` Deployment has no available replicas
- **THEN** `just verify-progressive-delivery` exits non-zero with row `controller-available` as FAIL

### Requirement: Offline checks
`just check` SHALL run this capability's static, query, drill logic and probe tests with no
cluster access.

#### Scenario: Offline check
- **WHEN** `just check` runs on a machine with no kubeconfig
- **THEN** the progressive-delivery static, query, drill logic and probe tests run and pass

### Requirement: Live tests are labelled and bound to the platform cluster
Throwaway objects created by any progressive-delivery live test SHALL carry the label
`oss-platform.dev/verify=progressive-delivery`, and every script MUST act only on the
foundation's cluster through its dedicated kubeconfig.

#### Scenario: Throwaway objects labelled
- **WHEN** the drill's fail-safe step or a `cs-*` check creates an object
- **THEN** the object carries `oss-platform.dev/verify=progressive-delivery` and is deleted before the run ends

#### Scenario: Scripts use the dedicated kubeconfig
- **WHEN** a progressive-delivery recipe is started from a shell whose `KUBECONFIG` points at another cluster's file
- **THEN** every kubectl and plugin call uses the foundation's dedicated kubeconfig with context `k3d-oss-platform`
- **AND** the Python helpers, started directly with a foreign `KUBECONFIG`, exit non-zero before calling any cluster
