# Progressive delivery

Canary releases for production (OpenSpec change `add-progressive-delivery`): Argo Rollouts, an
OpenChoreo component type that renders production as a canary Rollout, Prometheus analysis that
rolls a failing or unmeasurable canary back on its own, production releases recorded in git, and
a repeatable canary drill that proves all of it.
Why production is a Rollout that references a parked Deployment is in
[ADR 011](adr/011-ship-production-as-a-canary-through-workloadref.md).

| Path | Holds |
| --- | --- |
| [`platform/progressive-delivery/argo-rollouts/`](../platform/progressive-delivery/argo-rollouts/) | the kustomization over Argo Rollouts' release manifests: namespace, hardening patches, read-only dashboard role, dashboard NodePort and ingress policy |
| [`platform/progressive-delivery/component-types/rollout-service.yaml`](../platform/progressive-delivery/component-types/rollout-service.yaml) | the golden-path ClusterComponentType `rollout-service` |
| [`platform/progressive-delivery/analysis/success-rate.yaml`](../platform/progressive-delivery/analysis/success-rate.yaml) | the platform's canary analysis, a ClusterAnalysisTemplate |
| [`platform/progressive-delivery/monitoring/podmonitor.yaml`](../platform/progressive-delivery/monitoring/podmonitor.yaml) | the PodMonitor that scrapes every `rollout-service` pod with its pod-template hash |
| [`platform/progressive-delivery/openchoreo/cluster-agent-rbac.yaml`](../platform/progressive-delivery/openchoreo/cluster-agent-rbac.yaml) | the data-plane agent's role for Rollouts |
| [`platform/progressive-delivery/probe/`](../platform/progressive-delivery/probe/) | the drill's probe: Go sources, Dockerfile and [its README](../platform/progressive-delivery/probe/README.md) |
| [`platform/progressive-delivery/drill/`](../platform/progressive-delivery/drill/) | the drill's project, component, workload, load Job and fail-safe Rollout |
| [`releases/`](../releases/) | the production release records ([README](../releases/README.md)) |
| `versions.env` (`# --- progressive-delivery ---`) | manifest checksums, image digests, kustomize, the probe's build images and the published probe |

## Recipes

| Recipe | Runs | Does |
| --- | --- | --- |
| `just install-progressive-delivery` | server | `install-rollouts`, then `apply-rollout-service`. The layer's step in `just create-platform`; running it again changes nothing. |
| `just install-rollouts` | server | Verifies the release manifests, renders them with the pinned kustomize and applies them server-side; waits for the five CRDs and both Deployments. |
| `just apply-rollout-service` | server | Applies the agent role, the analysis template and the PodMonitor, then the component type after a server-side dry run. |
| `just fetch-rollouts` | anywhere | Downloads the two release manifests into `${XDG_CACHE_HOME:-~/.cache}/oss-platform/argo-rollouts/<version>/` and verifies their SHA-256. |
| `just open-rollouts` | workstation | `just open-tunnels rollouts`: the read-only dashboard at <http://localhost:3100/rollouts>. |
| `just release-canary <component> <release> [namespace]` | workstation | Records a production release in `releases/` and applies it; prints the git commands. |
| `just export-release <component> <release> [namespace]` | server | Prints a ComponentRelease as a cleaned snapshot. |
| `just apply-release <component> [namespace]` | server | Applies one record after checking its owners. |
| `just apply-releases` | server | Applies every record; skips unregistered components with a WARN. |
| `just list-releases <component> [namespace]` | server | Lists the component's releases with image, age and bound environments. |
| `just get-rollout <component> [namespace]` | server | Shows the production Rollout: step, weight, ReplicaSets, pods, AnalysisRuns. |
| `just promote-rollout <component> [namespace] [--full]` | server | Promotes a paused canary one step, or past every step. |
| `just abort-rollout <component> [namespace]` | server | Aborts a canary: every pod goes back to the stable release. |
| `just apply-drill` / `just delete-drill` | server | Creates or removes the drill's project, component and workload. |
| `just drill-canary [component] [namespace]` | server | The canary drill (see [Drill](#drill)). |
| `just verify-progressive-delivery` | server | Read-only, one PASS or FAIL row per check (see [Verification](#verification)). |
| `just build-rollout-probe` | anywhere with Docker | Tests and builds the probe image (CI publishes it). |
| `just check-progressive-delivery` | anywhere, part of `just check` | The offline checks (see [Offline checks](#offline-checks)). |

## Interfaces

What this layer takes from the layers before it, confirmed against the merged files (task 1.1,
2026-12-01). Where the change's design said otherwise, the merged files won and this layer
follows them.

| Interface | Value (owner) | Used for |
| --- | --- | --- |
| Versions file | `versions.env`: `<TOOL>_VERSION` or `<TOOL>_VERSION_KEY`, `<TOOL>_SHA256_LINUX_AMD64` (the suffix `install-tools.sh` resolves on x86-64), tool groups `TOOLS_CHECK` and `TOOLS_SERVER`, one installer row per tool (bootstrap-repository) | the layer's new keys under `# --- progressive-delivery ---`; kustomize joins both groups with one installer row |
| Reused pins | `ARGO_ROLLOUTS_VERSION` and `KUBECTL_ARGO_ROLLOUTS_VERSION_KEY` (add-platform-foundation), `GATEKEEPER_VERSION` for gator, `OPENCHOREO_VERSION`, `PROMTOOL_VERSION` and `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256` (add-observability) | read, never redefined (`tests/progressive-delivery/versions.bats`) |
| Recipes | `[verb]-[noun]` in `just/<capability>.just`; a server recipe is `[group('server')]` plus `[positional-arguments]` with the body `@scripts/on-server.sh {{ recipe_name() }} "$@"`; a recipe may carry several groups (repository-workflow) | every recipe here also carries `[group('progressive-delivery')]` |
| Script layout | `scripts/<capability>/<recipe>.sh`, tested by `tests/<capability>/`; `on-server.sh` resolves the single `scripts/*/<recipe>.sh` (repository-workflow, AGENTS.md) | `scripts/progressive-delivery/<recipe>.sh` and `tests/progressive-delivery/`, not the `scripts/<recipe>.sh` the change's design named |
| Shell library | `scripts/lib/common.sh` (`load_versions`, `die`, `require_cmd`), `kube.sh` (dedicated `KUBECONFIG`, context `k3d-oss-platform`, `require_cluster`, `wait_for_deployments`), `report.sh` (`check`, `warn_check`, `skip_check`, `report_exit`, `VERIFY_ROWS`) | every server script |
| Ports | registry row `rollouts`: server `127.0.0.1:3100` → NodePort 30031, workstation 3100, default tunnel, URL `http://localhost:3100/rollouts` (add-platform-foundation, `platform/foundation/ports.tsv`) | the dashboard Service; `just open-rollouts` is `just open-tunnels rollouts` |
| Images | built in GitHub CI, pulled from GHCR; nothing is built on the server (add-platform-foundation, ADR 005) | the probe image |
| OpenChoreo | namespace `default`, pipeline `default` (`development` → `staging` → `production`), ClusterProjectType `default`, data-plane ServiceAccount `openchoreo-data-plane/cluster-agent-dataplane`, one ProjectReleaseBinding per environment per Project (add-openchoreo-core) | the agent's Rollout role, the drill project |
| Guardrails | constraint `production-requires-argo-rollouts`; workload constraints select `openchoreo.dev/environment` in `staging` and `production`; the Gatekeeper `Config` excludes `argo-rollouts`; scan data in `policies/vulnerability-scan/constraint.yaml` (`vulnerabilityData`) and coverage data in `policies/code-coverage/constraint.yaml` (`coverageData`, keyed by the full 40-character `commit-sha`); `just verify-policies --require-rollouts` (add-policy-guardrails) | the type's defaults, the probe's data entries, the drill's preconditions |
| Observability | Prometheus at `openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091`; every monitor selector empty; `allow-prometheus-api` admits `argo-rollouts` on 9090; ServiceMonitor `monitoring/argo-rollouts` and the Grafana dashboard uid `9zNpieqik` are owned there; the canonical scrape policy `platform/observability/scrape-access-networkpolicy.yaml`; `just verify-promql <platform\|rollouts\|production\|teams>`, `just query-prometheus`, `scripts/observability/promql.sh query --via apiserver`; promtool 3.15.1 (add-observability) | the analysis, the PodMonitor, the type's scrape policy, verification |
| Runtime security | `create-platform` runs `install-falco` after `apply-policies` and again after `install-observability` (add-runtime-security) | bring-up order: `install-progressive-delivery` follows the second `install-falco` |

## Install

`just install-progressive-delivery` (also the last step of `just create-platform`) installs Argo
Rollouts v1.10.2 (`ARGO_ROLLOUTS_VERSION`, the same key the foundation pins the
`kubectl-argo-rollouts` plugin with), then the layer's own objects.

- **Pinned and verified.** `just fetch-rollouts` downloads the release's `install.yaml` and
  `dashboard-install.yaml` into `${XDG_CACHE_HOME:-~/.cache}/oss-platform/argo-rollouts/<version>/`
  and checks them against `ARGO_ROLLOUTS_INSTALL_YAML_SHA256` and
  `ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256` before moving them into place. A mismatch names the
  file and both digests, does not keep the mismatching manifest and applies nothing. Nothing
  upstream is vendored.
- **Rendered with the pinned kustomize.** `scripts/progressive-delivery/render.sh` copies
  `platform/progressive-delivery/argo-rollouts/` and the verified manifests into a temporary tree,
  pins both images to `ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST` and
  `ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST`, and runs kustomize 5.8.3 (`KUSTOMIZE_VERSION`, in both
  tool groups), never kubectl's embedded copy.
- **Server-side apply.** The `rollouts` and `analysisruns` CRDs are larger than client-side
  apply's 262 144-byte annotation, so the only apply path is
  `kubectl apply --server-side --field-manager=oss-platform`. It waits for the five
  `argoproj.io` CRDs to be Established and both Deployments to be Available. A second run changes
  nothing: no conflict, and the controller pod keeps its UID and restart count.
- **Hardened.** Both images run as `USER 999`, which upstream leaves implicit (the root-prevention
  policy reads a missing `runAsUser` as root) or does not set at all (the dashboard has no security
  context upstream). The patches set `runAsNonRoot`, UID and GID 999, seccomp `RuntimeDefault`, no
  privilege escalation, all capabilities dropped, a read-only root filesystem (the dashboard gets
  an emptyDir on `/tmp` and `HOME=/tmp`), requests and limits, and `imagePullPolicy:
  IfNotPresent` (the images are pinned by digest).
- **Guardrails.** The guardrails' Gatekeeper `Config` excludes `argo-rollouts` from every process
  (add-policy-guardrails D3), so nothing there is judged live, and the CVE and coverage policies,
  which judge application releases, do not apply to platform namespaces. Root prevention is still
  proved offline: `just check-progressive-delivery` runs `gator verify` with the root-prevention
  template and constraint against the rendered controller and dashboard placed in a namespace
  labelled `openchoreo.dev/environment=production`, plus a control case without the controller's
  `runAsUser` that must be denied.
- **Live policy examples.** Once the CRDs exist, `just verify-policies --require-rollouts` runs
  every Rollout example of the guardrails; on 2026-12-01 all 91 rows passed and none was skipped.

## Dashboard

The Argo Rollouts dashboard runs in the cluster behind the foundation's port registry row
`rollouts`: Service `argo-rollouts-dashboard` is `NodePort` 30031, which k3d publishes on the
server's `127.0.0.1:3100` only. Open it from the workstation with `just open-rollouts` (the same as
`just open-tunnels rollouts`): <http://localhost:3100/rollouts>.

- **Read-only.** Upstream's role lets the dashboard update and patch every Rollout and Deployment,
  and its API serves unauthenticated promote, abort, retry, undo, restart and set-image calls. Our
  ClusterRole keeps only `get`, `list` and `watch` (and `list`, `watch` on pods), so every such
  call is refused by the API server: a `PUT …/promote` answers HTTP 500 with "cannot patch resource
  rollouts/status", and the Rollout does not change. Promote and abort happen only through
  `just promote-rollout` and `just abort-rollout`.
- **Pods are refused on the ClusterIP and the node port.** Loopback binding protects the dashboard
  from the network, not from the cluster. `argo-rollouts-dashboard-ingress` admits TCP 3100 from
  `0.0.0.0/0` except the pod CIDR `10.42.0.0/16`: the k3d load balancer that forwards the host
  port is outside the pod network and kubelet probes come from the node, so the tunnel and
  readiness work, while a pod is refused on both the ClusterIP and `<node IP>:30031` (measured,
  see [Verified behaviour](#verified-behaviour)).
- **Known limit: the load-balancer path.** The policy must admit the k3d load-balancer container,
  because the tunnel arrives from it, so a pod that connects to that container's address on the
  cluster's Docker network (port 30031) comes back to the dashboard through it, as
  add-observability records for Grafana. It still gets a read-only view: every write is refused
  by the API server, which is the control on that path (the spec says so). Tenant egress policies
  (`add-team-tenancy`) are the place to close the detour.

## Component type

Pick `deployment/rollout-service` for a request-serving component (it is the golden-path type
add-osp-cli registers apps with). It renders, in every environment, the Deployment, the Service,
the HTTPRoutes of the endpoint's visibilities, the secret and file resources of the upstream
`service` type, and a `prometheus-scrape` NetworkPolicy; in `production` it also renders the
Rollout, and parks the Deployment at `replicas: 0`.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `runAsUser` | 65534 | UID and GID of the pod (65532 for distroless nonroot images) |
| `readinessPath` | `/health` | readiness `httpGet` path, `timeoutSeconds: 3` |
| `livenessPath` | `/health/liveness` | liveness `httpGet` path, Kubernetes' default timings |
| `commitSha` | `""` | the full 40-hex commit SHA, when the image tag is not one |
| `analysis.requestsMetric` | `http_requests_total` | the request counter the analysis reads; a metric name only |
| `analysis.errorFilter` | `status=~"5.."` | one label matcher that marks errors |

| Environment config | Default | Meaning |
| --- | --- | --- |
| `replicas` | 1 | the Deployment's replicas, or in production the Rollout's (at least 4) |
| `resources` | 100m / 256Mi requests and limits | as upstream |
| `imagePullPolicy` | `IfNotPresent` | as upstream |

- **Production.** `includeWhen: ${metadata.environmentName == "production"}` on the Rollout and the
  same test in the Deployment's replica expression; there is no developer switch to forget. The
  Rollout's steps are 25% / pause until promoted / 50% / 30 s / 75% / 30 s, with the
  `success-rate` analysis in the background from step 1. It never renders `spec.paused`, so
  OpenChoreo's re-apply never undoes a promote. Validations refuse a production binding with fewer
  than 4 replicas ("production canaries need at least 4 replicas so each 25% step moves a whole
  pod"), and the type allows no traits (an autoscaler would scale the parked Deployment) and no
  build workflows.
- **One HTTP endpoint.** The container port is the workload's single HTTP endpoint's `port`, named
  `http`; the probes, the PodMonitor and the scrape policy use that name. Validations refuse no
  HTTP endpoint, two of them, or one whose `port` differs from its `targetPort` (OpenChoreo's own
  policy opens `port` on the pod).
- **Configuration.** Plain variables, including production `workloadOverrides`, are rendered inline
  in the pod template, so a configuration-only release starts a canary with a new pod-template
  hash, and a stable pod started after an abort still gets the stable values. Secret variables keep
  their content-hashed Secret through `envFrom`.
- **Security defaults.** `runAsNonRoot`, `runAsUser`/`runAsGroup`/`fsGroup` from `runAsUser`,
  seccomp `RuntimeDefault`, no service account token, no privilege escalation, all capabilities
  dropped, a read-only root filesystem with an emptyDir on `/tmp`.
- **`commit-sha`.** The Deployment and the Rollout carry `commit-sha` from `commitSha`, else from an
  image tag of exactly 40 lower-case hex characters (any `@digest` ignored), else not at all, so the
  coverage policy denies the release loudly. OpenChoreo exposes no Workload annotations to the type,
  so the image tag is authoritative: tag images with the full commit SHA.
- **Cross-origin calls only outside production.** Outside production the external routes carry
  upstream's CORS filter (any origin, no credentials), so the portal's API console can call them;
  in `production` the filter is not rendered, so no other website can read a production API from
  a visitor's browser.
- **`/metrics` is not public.** Every external HTTPRoute starts with a rule for
  `/<component>-<endpoint>/metrics` that has no backend, so the gateway answers it itself and never
  forwards it; every other path still reaches the Service, and Prometheus scrapes the pods directly.
  With an endpoint `basePath` other than `/`, the rule also hides the app's own
  `<basePath>/metrics`.
- **Known limits.** OpenChoreo's portal and `occ` show production as suspended, because the primary
  workload is the parked Deployment; `just get-rollout` and the dashboard are the production views.
  Mounted config files still share one ConfigMap between stable and canary pods. The split follows
  replica counts (25% is one pod in four), not exact traffic weights.

## Analysis

`success-rate` is one ClusterAnalysisTemplate, platform policy that a release cannot weaken. The
Rollout passes the namespace, the canary's pod-template hash and the two `analysis.*` parameters.
Both metrics start 60 s after the analysis does, measure every 30 s and fail the run on their
second failed measurement (`failureLimit: 1`); the run's failure aborts the Rollout.

- **`canary-scraped`** counts the canary's targets whose `up` is 1 (`… or vector(0)`) and needs
  at least 1. A canary that Prometheus cannot see is aborted, never promoted.
- **`success-rate`** is `1 - errors/requests` over the canary's own series and needs 0.95. The
  denominator's `> 0` turns an idle canary's `0/0` into an empty vector that `or vector(1)`
  replaces, and `or vector(0)` covers "no error series yet": an idle canary scores 1, half errors
  0.5, only errors 0, and stable pods never count. `just check-progressive-delivery` proves these
  cases with promtool 3.15.1.
- **Fail-safe.** A measurement that cannot reach Prometheus or whose query fails is an error; after
  Argo's default four consecutive errors the run ends in `Error`, which aborts the Rollout too.
- **Timing.** With every second request failing under about 10 requests per second, the run fails
  about 90 s after the canary starts (measurements at +60 s and +90 s), well inside the 5-minute
  budget.
- **Workload metrics contract.** The pods serve a Prometheus request counter on port `http` at
  `/metrics`, with a label that tells errors apart (the probe's README describes it). The
  PodMonitor `argo-rollouts/rollout-service` scrapes every pod labelled
  `oss-platform.dev/scrape: "true"` every 15 s and attaches `rollouts_pod_template_hash`; the type's
  `prometheus-scrape` policy admits the platform Prometheus on port `http`, with the same source
  as the canonical `platform/observability/scrape-access-networkpolicy.yaml`. A scraped app with no
  request counter scores 1 for ever and is never aborted by its error rate: quiet canaries pass by
  design.
- **Trust.** `analysis.errorFilter` accepts one label matcher, so a component cannot break out of
  the platform query, but which value counts as an error is the team's reviewed choice; a filter
  that never matches disables the component's own rollback.

The Rollouts metrics come from add-observability: its ServiceMonitor `monitoring/argo-rollouts`
(`honorLabels: true`, so `rollout_info` keeps the Rollout's namespace) and the "Argo Rollouts"
Grafana dashboard (uid `9zNpieqik`). This layer ships no copy of either. To see a canary's series:

```sh
just query-prometheus 'count by (rollouts_pod_template_hash) (http_requests_total{namespace=~"dp-default-rollout-drill-production-.*"})'
just query-prometheus 'rollout_info{strategy="canary"}'
```

## Releasing

Production releases are recorded in git under [`releases/`](../releases/README.md):
`releases/<namespace>/<component>/production.yaml` is the production ReleaseBinding, whose
`spec.releaseName` is the release line, next to a cleaned snapshot of each recorded
ComponentRelease.

```sh
just list-releases rollout-drill
just release-canary rollout-drill <release>
just get-rollout rollout-drill
```

`release-canary` runs on the workstation: it exports the release (and stops before touching a file
when it does not exist), writes the snapshot and the release line, applies them (delegated) and
prints the `git add` and `git commit` commands. The Rollout then starts a canary and pauses at 25%.
`just apply-releases` re-applies every record, skipping with a `WARN` any component whose
Component, Project, production ProjectReleaseBinding or cell namespace is missing, so a rebuilt
cluster gets its production back as components are registered. Both apply recipes, and
`just check` offline, refuse a record that is not exactly one object of the expected kind, name,
namespace, environment and owner. Snapshots are public, plain environment values included, so
`release-canary` refuses a release whose plain variable names look like credentials.

## Promote and abort

```sh
just get-rollout <component> [namespace]
just promote-rollout <component> [namespace]          # the next step; --full skips the rest
just abort-rollout <component> [namespace]
```

Each finds the component's single production Rollout by its labels
`openchoreo.dev/namespace`, `openchoreo.dev/component` and `openchoreo.dev/environment=production`
(and lists what it found when there is none or more than one), then runs the pinned plugin with the
platform's kubeconfig. Promote and abort change only the Rollout's status and `spec.paused`, which
OpenChoreo never renders. After an abort the Rollout is Degraded with every pod on the stable
release; recording the stable release again (`just release-canary <component> <stable release>`)
returns it to Healthy without a new canary. The dashboard is read-only and cannot do either.

## Drill

`just drill-canary [component] [namespace]` proves the capability on a live component, by default
the probe component `rollout-drill` (`just apply-drill` creates its project, with development and
production bindings, and checks that development renders one Deployment with 1 replica and no
Rollout; `just delete-drill` removes it; its release record stays). It takes about 10 minutes.
Every canary is a `workloadOverrides` env change on the live production binding, built in memory
from the committed record and merged into the record's own overrides; the drill never edits a
file, and it re-applies the record at the end, whatever happened, which removes its overrides and
keeps the record's.

| Step | Checks |
| --- | --- |
| 0 | `verify-progressive-delivery` (but `production-rollouts-healthy`, which the baseline check replaces for the drill's own Rollout) and `verify-policies --require-rollouts` pass; the drill project and the committed record are applied (on a first run without a record, the latest development release is bound in memory and the drill prints the `release-canary` command that records it); the baseline is Healthy 4/4 (a Rollout left mid-canary by a killed run is promoted or retried back to Healthy first); no audit violation in the namespace; a plain Deployment there is denied by `production-requires-argo-rollouts` |
| 1 | `APP_VERSION=1.1.0`: paused at step 1 with one canary and three stable pods; 200 requests on new connections put 10-40% on `1.1.0`; `up` is 1 for the canary and stable hashes; a 3-minute load at 5 requests per second leaves the AnalysisRun Running with at least 3 successful measurements of each metric |
| 2 | `promote`: Healthy 4/4, 40 requests answer only `1.1.0` |
| 3-4 | `APP_VERSION=1.2.0`, then `abort`: Degraded with 4 stable pods on `1.1.0`; back to `1.1.0`: Healthy without a new canary |
| 5-6 | `APP_VERSION=1.2.0` and `FAULT_EVERY=2` under 10 requests per second: the AnalysisRun fails on `success-rate` and the Rollout is aborted within 5 minutes, after which 40 requests answer only 200 on `1.1.0`; back to `1.1.0`: Healthy |
| 7 | In a throwaway namespace `pd-failsafe-<6 hex>`: pods cannot reach the dashboard (ClusterIP and NodePort) while they reach the controller's metrics; a canary that is not scraped fails `canary-scraped` and is aborted; a canary whose analysis cannot reach Prometheus ends in `Error` and is aborted; the namespace is deleted |
| 8 | The dashboard API lists the Rollout Healthy with strategy Canary and refuses a promote; `rollout_info` has exactly one series for the Rollout with 4 available replicas; `verify-promql rollouts` and `production` pass |
| finally | The record is re-applied, an aborted canary retried and promoted fully, and the Rollout waited for until Healthy |

Each check prints a PASS or FAIL line (and a JSON row with `VERIFY_ROWS` set on the server); the
first failure stops the drill, which then restores and exits non-zero naming the check. A SIGHUP,
SIGTERM or Ctrl-C sent to the drill fails the current check the same way, so the restore still
runs; a second SIGHUP or SIGTERM during the restore is ignored. When the ssh session of
`just drill-canary` drops, the drill keeps running on the server (just, the session's leader,
takes the hang-up) and restores at its end. The summary goes to `.evidence/progressive-delivery/<UTC timestamp>.md` on the server (gitignored, so
syncs keep it). For another app, pass its component and namespace; `DRILL_PATH` (default `/`) and
`DRILL_VERSION_KEY` (default `APP_VERSION`) adapt the load and the version check, and the app must
honour `FAULT_EVERY` for step 5. The load Jobs, the plain Deployment of step 0 and the fail-safe
namespace carry `oss-platform.dev/verify=progressive-delivery`.

**Recovering by hand.** A run killed outright (SIGKILL, a reboot) cannot restore. The next
`just drill-canary` recovers on its own: it re-applies the record and takes the Rollout back to
Healthy before it judges anything. To recover without running the drill, re-apply the record,
which removes the drill's overrides, and finish a canary of the recorded release if one is left:

```sh
just apply-release rollout-drill
just get-rollout rollout-drill                # Healthy, or Paused on a canary of the recorded release
just promote-rollout rollout-drill --full     # only when it is Paused
```

A leftover throwaway namespace `pd-failsafe-<6 hex>` carries the verify label and can be deleted.

## Verification

`just verify-progressive-delivery` is read-only and prints one PASS or FAIL row per check id,
through `scripts/lib/report.sh` (JSON rows with `VERIFY_ROWS` set on the server):
`rollouts-crds`, `controller-available`, `dashboard-available`, `plugin-version` (the plugin's
first line matches `kubectl-argo-rollouts: v1.10.2` or `v1.10.2+<sha7>`, and equals
`ARGO_ROLLOUTS_VERSION` and the controller's image tag), `dashboard-api`, `dashboard-read-only`,
`dashboard-read-only` (`kubectl auth can-i` answers no for update, patch, create and delete on
Rollouts, on their `status` subresource, asked with `--subresource=status`, and on Deployments),
`dashboard-ingress-policy`, `analysis-template` (the live template equals the committed one),
`pod-monitor`, `component-type`, `agent-rbac` (the cluster agent may create and delete Rollouts in
a production namespace and may not create ClusterAnalysisTemplates), `rollouts-metrics` and
`production-rollouts-healthy`. `--skip <id>` prints that row as SKIP instead (the drill skips
`production-rollouts-healthy`).

## Offline checks

`just check-progressive-delivery`, part of `just check` and CI, needs no cluster:

- `pins` and `probe-pins`: the layer's keys, and the probe's pinned tag equals
  `probe-tag.sh` with coverage of at least 80 and scan data in the guardrails;
- `releases`: every record and snapshot under `releases/` is one object of the expected kind,
  name, namespace, environment and owner (see [`releases/README.md`](../releases/README.md));
- `fetch`: the release manifests are cached and verified;
- `unittest`: the component type's structure and expressions, the analysis queries under promtool
  (and two mutations that must fail), the drill's logic, the whole drill against a fake cluster
  (a failure part-way, a hang-up, a Rollout left mid-canary) and its process launcher;
- `bats`: every script of the layer with fakes, and the kustomize render;
- `guardrails`: root prevention against the rendered controller and dashboard;
- `probe`: the probe Dockerfile's test stage (gofmt, vet, tests, 80% coverage floor).

## Verified behaviour

Measured on the server on 2026-12-01 (k3s v1.36.6, OpenChoreo v1.3.3, Argo Rollouts v1.10.2).

| Check | Result |
| --- | --- |
| S1: the webhook accepts `rollout-service`; a production binding with `replicas: 4` | Accepted. The RenderedRelease held the Deployment at `replicas: 0` and the Rollout with `workloadRef` and `pause: {}`; the data plane had both; the Rollout went Healthy 4/4 and the binding `Ready=True` (`ResourcesReady` reason `ReadyWithSuspendedResources`). Over more than two requeue intervals (22:59 to 23:08 UTC) the Rollout's revision did not change. The controller log showed no deprecated-API or watch error; it logged one optimistic-concurrency retry at creation and a benign `Unable to Process Create request` warning for leases and ReplicaSets. |
| S4: the CEL forms of D10 | Four-argument `transformList`, two-variable `all`, `split`, `matches`, `substring` and `oc_omit()` in an annotations map compile. Joining OpenChoreo's typed env, volume-mount and volume lists with a list of maps needs `dyn()` on each operand (the webhook type-checks). |
| S2: configuration-only canaries | A production `workloadOverrides` change of `APP_VERSION` gave a new pod-template hash and paused at 25% (1 canary, 3 stable); after `abort`, one stable pod was deleted and its replacement, like the other three, reported `APP_VERSION=1.0.0`. Re-applying the record without the override returned the Rollout to Healthy without a new canary. A Workload change (a new image) recorded with `release-canary` also started a canary that paused at 25%. |
| S3: the drill project | Both `dp-default-rollout-drill-{development,production}-*` namespaces appeared with their environment labels; exactly one Rollout carries the three OpenChoreo labels; a load Job in the production namespace got 200 answers, 49 of 200 on the canary; Prometheus showed `up` 1 for the canary hash and request series for both hashes. |
| S5: dashboard reachability | Through the k3d load balancer on `127.0.0.1:3100` and the `just open-rollouts` tunnel the UI and API answer 200, and the readiness probe passes; a pod (in a throwaway namespace on the pod network) times out on the ClusterIP and on `<node IP>:30031` while it reaches the controller's metrics Service. No fallback was needed. The drill repeats this proof on every run. |
| Load-balancer detour | A pod that connects to the k3d load-balancer container's address (`172.19.0.3:30031`) reaches the dashboard UI (HTTP 200), as add-observability found for Grafana; documented under [Dashboard](#dashboard). The read-only role still refuses every write. |
| S6: anonymous pull | The package that the workflow published inherited the repository's public visibility; the server pulled the pinned probe with no credentials. Fallback F-B was not needed. |
| Idempotence | `just install-progressive-delivery` twice and `just apply-releases` on a matching cluster: no conflict, the controller pod kept its UID and zero restarts, and the Rollout's revision did not change. |
| Production policies | The production release was first denied until the probe's scan and coverage data were published with `just apply-policies` (Gatekeeper named both missing entries); afterwards there were no audit violations in the namespace, and a plain Deployment there is denied by `production-requires-argo-rollouts`. |
| Negative renders (task 5.8) | `replicas: 2` in production: `Ready=False`, reason `RenderingFailed`, "production canaries need at least 4 replicas so each 25% step moves a whole pod", nothing applied in the namespace. The `horizontal-pod-autoscaler` trait: the Component is `Ready=False`, reason `InvalidConfiguration`, "no traits are allowed, but component has 1 trait(s)", and no release is created. `port: 80`, `targetPort: 8080`: rendering fails with the port message. |
| Development render (task 5.7) | Measured on 2026-12-02: `just apply-drill` reported "development render: one Deployment with 1 replica, no Rollout"; the development cell namespace held Deployment `rollout-drill-development-*` with `spec.replicas: 1` and no Rollout, while production held Deployment `rollout-drill-production-*` at 0 and its Rollout at 4 (S1). `apply-drill` checks this on every run, so every drill repeats it. |
| Two HTTP endpoints (task 5.8, 2026-12-02) | A throwaway component (labelled `oss-platform.dev/verify=progressive-delivery`, deleted afterwards) with HTTP endpoints `http` and `admin`: its development binding was `Ready=False`, reason `RenderingFailed`, "component type validation failed: rule[1] … a rollout-service needs exactly one HTTP endpoint; it serves traffic, probes and metrics", and nothing was rendered in the namespace. |
| Production CORS (2026-12-02) | A throwaway component with an `external` endpoint, bound to development and, with `replicas: 4`, to production (labelled, deleted afterwards): the development route had the filters `URLRewrite` and `CORS`, and a preflight through the gateway with `Origin: https://example.invalid` was answered with `access-control-allow-origin`; the production route had only `URLRewrite`, its Rollout went Healthy, and neither the preflight nor a GET carried any `access-control-*` header. |
| `commit-sha` (task 5.9) | A 40-hex tag and a 40-hex tag with digest give the tag; a 7-hex tag and `latest` give no annotation; the `commitSha` parameter wins over a `latest` tag. The `latest` production release is denied by the coverage policy ("Missing required annotation: commit-sha") and the scan policy, and nothing reaches the namespace. |
| External `/metrics` (task 6.6) | Through the gateway on `127.0.0.1:19080`, `/<component>-http/metrics`, `/<component>-http/metrics/` and the encoded `/<component>-http/%6Detrics` all answer 500 from the gateway ("invalid route configuration detected and replaced with a direct response": kgateway normalises the encoded path before matching, so the prefix rule catches it), with no `# HELP` line; `/<component>-http/health` and `/` answer 200; Prometheus shows `up` 1 for the pod. No fallback was needed. |
| Consumer checks (task 6.4) | `just verify-promql rollouts` and `production` pass; `rollout_info` keeps the production namespace; Grafana's search for uid `9zNpieqik` returns "Argo Rollouts" in folder Delivery. |
| Verification | `just verify-progressive-delivery` passed its 13 rows; with the controller scaled to 0 it exited non-zero with `controller-available` FAIL. After review (2026-12-02) it asks about the status subresource with `--subresource=status`: the dashboard's service account gets no for `patch` there while the controller's gets yes, which shows the flag is honoured; the cluster agent may delete Rollouts in the production namespace. With `--skip production-rollouts-healthy` it printed "12 passed, 0 failed, 1 skipped". |
| Drill | `just drill-canary` passed end to end in about 10 minutes (twice in a row, the second after the restore fix below): canary share 50 of 200 (25%); AnalysisRun Running with 5 successful measurements of each metric; automatic abort 94 s after the faulty canary started; the unscraped canary aborted on `canary-scraped` after 92 s; the unreachable analysis ended in `Error` and aborted; the dashboard listed the Rollout Healthy and refused a promote with HTTP 500 "forbidden". A failed run (an early version without the load warm-up) restored the record and exited non-zero naming the check. Another early version declared the restore done before OpenChoreo had re-rendered the record, which left a canary of the baseline paused at 25%; re-applying the record with `just apply-release rollout-drill` and `just promote-rollout rollout-drill --full` returned it to Healthy on the baseline with no overrides, and the drill now waits until each binding change has reached the Deployment and the Rollout before it judges the state. |
| Interrupted drill (2026-12-02) | A SIGHUP sent to the drill during `analysis-healthy` failed that check with "received SIGHUP", and the restore passed in 5 s: the binding had no overrides and the Rollout was Healthy on the baseline. Dropping the `ssh -t` session of `just drill-canary` did not reach the drill (just, the session's leader, took the hang-up): it ran on, its output discarded. A run killed with SIGKILL while paused at 25% left `APP_VERSION=1.1.0` on the live binding and the Rollout Paused at step 1; the next `just drill-canary` re-applied the record, found the Rollout back on the baseline and passed end to end in 9.5 minutes (canary share 62 of 200, automatic abort after 94 s, the unscraped canary aborted after 92 s). |
| Bring-up from an empty cluster (task 10.3) | `just delete-cluster`, then `just create-platform` (cluster, OpenChoreo, Gatekeeper, policies, observability, progressive delivery) exited 0 in 22 minutes (2026-12-02). Then `just apply-drill`, `just apply-releases` (1 applied, recreating `rollout-drill-5fc65fb7c9` from its snapshot), `just drill-canary` (every check passed; canary share 29 of 200, automatic abort after 94 s) and `just verify-progressive-delivery` (13 passed) all exited 0. Earlier, with the drill project deleted, `just apply-releases` skipped the record with "WARN default/rollout-drill skipped: Component default/rollout-drill does not exist" and exited 0, and `just apply-release rollout-drill` failed naming the Component. |
| Probe workflow | The first push published the tag and the scan reported 0 critical and 0 high; a later run for the same sources reported "tag exists, not pushed". |
