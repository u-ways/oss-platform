# Proposal: add observability

## Why

The capstone asks for two things that only metrics can prove: Grafana shows the production pods of
the API that was released as a canary, and the Argo Rollouts metrics and dashboard show that
Rollout. Progressive delivery also needs a Prometheus that its AnalysisTemplate can query, so a
bad canary aborts on its own. The course's integration module adds a third: a new team's
namespaces show up in Grafana. Today the platform has no metrics backend, no Grafana, no
dashboards and no way to check that metrics actually flow.

The earlier course build installed a second kube-prometheus-stack beside everything else. That
does not fit here. OpenChoreo's own metrics module, `observability-metrics-prometheus`, already
is a kube-prometheus-stack (chart 92.11.0, Prometheus Operator v0.94.1, Prometheus v3.15.1) and
already owns the `monitoring.coreos.com` CRDs. A second stack would mean two operators
reconciling the same custom resources, two Helm releases claiming the same CRDs, double scraping
and about 1.5 GiB more memory. The module also leaves gaps we have to close ourselves:

- Grafana is switched off in the module.
- PodMonitors, Probes and ScrapeConfigs are only picked up when they carry a `release` label.
- kube-state-metrics exports only nine pod metrics.
- The stock kube-prometheus-stack dashboards depend on recording rules that the module disables.
- The OpenChoreo observability-plane NetworkPolicy only admits traffic from inside its own
  namespace, so neither Grafana nor the Argo Rollouts controller could query Prometheus.
- OpenChoreo's per-component NetworkPolicies do not admit Prometheus, so a canary's own metrics
  could never be scraped and an analysis would see no data.

## What Changes

- **One metrics backend.** Install OpenChoreo's `observability-metrics-prometheus` module 0.8.0
  (the version OpenChoreo v1.3.3 pins) as the platform's only Prometheus, only Prometheus
  Operator and only owner of the `monitoring.coreos.com` CRDs. `add-openchoreo-core` installs
  the observability-plane core but never this module. If OpenChoreo's upstream k3d script
  installed it first, the install takes over the same release. A small values overlay:
  - selects every ServiceMonitor, PodMonitor, Probe, ScrapeConfig and PrometheusRule in every
    namespace, with no `release` label needed;
  - sets resource requests and limits;
  - adds container readiness, restarts and namespace labels (OpenChoreo environment and the
    platform's team label) to kube-state-metrics.

  An offline check fails if any other kube-prometheus-stack or Prometheus Operator appears in the
  repository.
- **Grafana.** Install the Grafana community chart 14.6.1 (Grafana 13.3.2) in a new `monitoring`
  namespace:
  - The admin password is generated per cluster into a Secret by the platform's secret helper.
  - There is no persistent volume, because every dashboard and the data source are provisioned
    from git.
  - Grafana listens on the node port from the port registry and opens on the workstation with
    `just open-grafana`.
  - The data source has the fixed uid `prometheus`.
  - The dashboard loader reads labelled ConfigMaps only in `monitoring` and `falco-system`, and it
    cannot read Secrets.
- **Prometheus and Alertmanager stay inside the cluster.** Neither gets a NodePort. Grafana's
  Explore view and `just query-prometheus` are the way to query Prometheus by hand. The port
  registry has no `prometheus` or `alertmanager` row (the foundation's contract C2), and an offline
  check keeps it that way.
- **Dashboards as code.**
  - "Platform / Workload pods", written by us: pick an environment, optionally a team, then a
    namespace, and see the namespace count, pods, phases, ReplicaSets (stable against canary),
    CPU, memory and restarts.
  - The official Argo Rollouts dashboard, vendored unmodified from the pinned Argo Rollouts tag
    (Apache-2.0, attributed in `NOTICE`, checked against a sha256).
- **Argo Rollouts monitoring, owned here.** A ServiceMonitor in `monitoring` selects the
  `argo-rollouts-metrics` Service in `argo-rollouts`, with `honorLabels: true` so the dashboard
  can filter by the Rollout's own namespace. It exists before `add-progressive-delivery` installs
  the controller, and starts scraping as soon as the controller appears. This change is the only
  owner of that ServiceMonitor, the dashboard and the promtool pin. An offline check fails if a
  copy appears anywhere else.
- **Network access.** An additive NetworkPolicy lets Grafana and the Argo Rollouts controller
  query Prometheus. A reusable scrape-access policy admits Prometheus to OpenChoreo component
  pods. `add-progressive-delivery`'s component type renders it into every namespace it deploys
  to. A live guard fails verification when any scrape target is down. A second policy isolates
  Grafana, so only the platform Prometheus and the tunnel reach it, and no pod can lock the admin
  user with failed logins.
- **PromQL checks.** A versioned file of named checks in sets (`platform`, `rollouts`,
  `production`, `teams`) and one runner. `just verify-promql <set>` runs a set and
  `just query-prometheus` runs one query. Queries go through Grafana's data source by default, or
  through the Kubernetes API server proxy. `just verify-observability` uses the runner, and the
  progressive delivery, team tenancy and capstone checks do too.
- **Recipes.** `install-observability`, `uninstall-observability`, `verify-observability`
  (read-only), `test-observability` (live tests that change the cluster and clean up),
  `verify-promql`, `query-prometheus`, `show-grafana-password`, `open-grafana`,
  `check-observability` (part of `just check`) and `update-rollouts-dashboard`. Each script is
  named after its recipe.
- **Spikes first.** On the real cluster, spike tasks prove the takeover of the module release, the
  NetworkPolicy paths (including the operator's admission webhook), Grafana's login protection and
  data source proxy, and the OpenChoreo environment labels before the recipes are written.
- **Docs.** `docs/observability.md`, an ADR ("Reuse OpenChoreo's metrics module as the only
  Prometheus"), and page 2 of `docs/masterplan.drawio` relabelled to show where Prometheus and
  Grafana really run.

## Capabilities

### New Capabilities

- `observability`: the platform's metrics backend and its single owner, metric collection
  conventions (monitor selection, labels, scrape access), Grafana and its access, dashboards as
  code, Argo Rollouts monitoring, the PromQL check contract used by verification, and the
  footprint budget.

### Modified Capabilities

None. `openspec/specs/` is empty. This change consumes `platform-foundation`, `platform-core` and
`policy-guardrails` but does not change their requirements.

## Impact

- New files:
  - `platform/observability/`: module overlay, Grafana values, NetworkPolicies, ServiceMonitor,
    dashboards, PromQL checks, guard patterns.
  - `scripts/observability/`: one script per recipe, the PromQL runner, the shared library and
    the manifest renderer.
  - `tests/observability/`: bats tests, promtool cases and fixtures.
  - `just/observability.just`, `docs/observability.md` and one ADR.
- Edited files:
  - `versions.env` gains the chart, image, dashboard and promtool pins; `TOOLS_CHECK` gains
    promtool.
  - `NOTICE` gains the Argo Rollouts dashboard attribution; `LICENSES/Apache-2.0.txt` is added if
    missing.
  - The root justfile imports the recipes; `just check` calls `check-observability`
    (`add-capstone-demo` later registers `verify-observability` in the aggregate `just verify`).
  - `platform/foundation/ports.tsv`: the `grafana` row (3000 → NodePort 30030) gets its `check`
    URL confirmed; `docs/access.md` is regenerated. No row is added for Prometheus or
    Alertmanager.
  - `platform/runtime-security/falco/rules/oss-platform-rules.yaml`: confirm `monitoring` is in
    `oss_platform_system_namespaces` (add-runtime-security already lists it).
  - `docs/masterplan.drawio` page 2 and its exported PNG.
  - The bring-up recipe runs `install-observability` after `install-falco`, then runs
    `install-falco` again so Falco's forwarding switches on (the order set by
    `add-policy-guardrails` and `add-runtime-security`). Until `add-runtime-security` lands, it
    follows `apply-policies`, and a comment marks where `install-falco` goes (D16).
- Cluster objects:
  - The module release in `openchoreo-observability-plane`: Prometheus, Alertmanager, Prometheus
    Operator, kube-state-metrics and the OpenChoreo metrics adapter.
  - Namespace `monitoring` with Grafana, the dashboards and the Argo Rollouts ServiceMonitor.
  - One NetworkPolicy in `openchoreo-observability-plane` (`allow-prometheus-api`) and one in
    `monitoring` (`grafana-ingress`).
- Footprint: about 1.2 GiB of memory requests and 3.9 GiB of limits, out of 27 GiB on the server.
  Verification fails if the stack's working set goes above 3 GiB. Prometheus keeps 10 days,
  capped at 8 GiB, on a 10 GiB `local-path` volume.
- Contracts for later changes:
  - The Prometheus URL is
    `http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091`
    (AnalysisTemplates). The API server proxy path is
    `/api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/`.
  - Dashboards are ConfigMaps labelled `grafana_dashboard: "1"`, in `monitoring` or
    `falco-system`.
  - Monitors need no `release` label.
  - Namespaces whose pods OpenChoreo isolates admit Prometheus with the scrape-access policy
    `allow-prometheus-scrape`. Team cells (`add-team-tenancy`) render the same canonical policy from
    their project type.
  - Verification uses the PromQL sets `rollouts`, `production` and `teams`.
  - promtool is pinned once, as `PROMTOOL_VERSION` (the running Prometheus version, 3.15.1) and
    `PROMTOOL_SHA256_LINUX_AMD64`.
  - The guardrails leave `monitoring` and `openchoreo-observability-plane` out of scope, because
    neither carries an environment label.

### Agreements with other changes

The sibling changes already reflect these agreements; they are recorded here so they stay in
step:

- `add-progressive-delivery` consumes this change's Argo Rollouts ServiceMonitor, dashboard,
  `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256` and `PROMTOOL_VERSION`, points its analysis at the
  Prometheus URL above with no selector label, and renders `allow-prometheus-scrape` from the
  `rollout-service` ClusterComponentType into every namespace it deploys to.
- `add-platform-foundation`'s contract C2: Grafana on NodePort 30030 (server and workstation
  port 3000); no Prometheus or Alertmanager row.
- `add-runtime-security`: the loader watches `falco-system`; the bring-up runs `install-falco`
  before and again after `install-observability`.
- `add-capstone-demo`: the masterplan label list includes the two relabelled page-2 boxes; the
  `observability` row of the layer registry lists the checks named in this change's design (D11).

### Out of scope

- The OpenChoreo observability-plane core (observer, cluster agent, plane registration), its
  OpenSearch modules and its NetworkPolicy. They belong to `add-openchoreo-core`, which always
  installs them. The core uses this Prometheus through the module's adapter with no change here.
- Alert routing and notifications, long-term metrics storage, and Grafana single sign-on through
  ThunderID.
- Gatekeeper and OpenChoreo control-plane dashboards. Falco's dashboard is owned by
  `add-runtime-security` and uses the dashboard contract above.
- Application instrumentation (`fastapi-app-template`) and the AnalysisTemplate itself
  (`add-progressive-delivery`).
- The live proof of the production and Rollouts checks. It needs a production Rollout, which only
  `add-progressive-delivery` creates. This change proves the queries offline, and the drill and
  the capstone run them live.

### Sources

- OpenChoreo v1.3.3 k3d install script, component NetworkPolicy generator and observability docs:
  <https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/k3d/k3d-install.sh>,
  <https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/networkpolicy/networkpolicy.go>,
  <https://openchoreo.dev/docs/getting-started/try-it-out/on-k3d-locally/>.
- Metrics module 0.8.0 chart, values and README:
  <https://github.com/openchoreo/community-modules/tree/observability-metrics-prometheus-0.8.0/observability-metrics-prometheus>.
- kube-prometheus-stack 92.11.0:
  <https://github.com/prometheus-community/helm-charts/tree/kube-prometheus-stack-92.11.0/charts/kube-prometheus-stack>.
- Grafana community chart 14.6.1 and Grafana 13.3.2 defaults:
  <https://github.com/grafana-community/helm-charts/tree/grafana-14.6.1/charts/grafana>,
  <https://github.com/grafana/grafana/blob/v13.3.2/conf/defaults.ini>.
- Argo Rollouts metrics and the example dashboard:
  <https://argo-rollouts.readthedocs.io/en/stable/features/controller-metrics/>,
  <https://github.com/argoproj/argo-rollouts/blob/v1.10.2/examples/dashboard.json>.
- Kubernetes NetworkPolicy semantics and StatefulSet PVC retention:
  <https://kubernetes.io/docs/concepts/services-networking/network-policies/>,
  <https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#persistentvolumeclaim-retention>.
