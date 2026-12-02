# Observability

Metrics for the platform (OpenSpec change `add-observability`): OpenChoreo's own metrics module
as the only Prometheus, Grafana with every dashboard and the data source kept in git, and named
PromQL checks that verification uses to prove workloads, production canaries included, are
visible. Why the module is reused instead of a second stack is in
[ADR 010](adr/010-reuse-openchoreo-metrics-module.md).

| Path | Holds |
| --- | --- |
| [`platform/observability/metrics-values.yaml`](../platform/observability/metrics-values.yaml) | the module's values overlay: every monitor selected without a label, memory requests and limits, namespace labels in kube-state-metrics |
| [`platform/observability/grafana-values.yaml`](../platform/observability/grafana-values.yaml) | Grafana: generated admin Secret, no persistence, one data source, the dashboard loader |
| [`platform/observability/clusterrole-dashboard-reader.yaml`](../platform/observability/clusterrole-dashboard-reader.yaml) | the loader's only role: ConfigMaps, never Secrets |
| [`platform/observability/networkpolicy-prometheus-api.yaml`](../platform/observability/networkpolicy-prometheus-api.yaml) | lets Grafana and Argo Rollouts query Prometheus |
| [`platform/observability/scrape-access-networkpolicy.yaml`](../platform/observability/scrape-access-networkpolicy.yaml) | the scrape-access template other layers render (never applied here) |
| [`platform/observability/servicemonitor-argo-rollouts.yaml`](../platform/observability/servicemonitor-argo-rollouts.yaml) | the only monitor of the Argo Rollouts controller |
| [`platform/observability/dashboards/`](../platform/observability/dashboards/) | Platform / Workload pods (ours) and the Argo Rollouts dashboard (vendored) |
| [`platform/observability/promql-checks.yaml`](../platform/observability/promql-checks.yaml) | the named PromQL checks, in sets |
| [`platform/observability/guard-patterns.txt`](../platform/observability/guard-patterns.txt) | the strings that mean a second Prometheus stack |
| `versions.env` (`# --- observability ---`) | chart checksums, the Grafana and loader image digests, the dashboard checksum, promtool |

## Recipes

| Recipe | Runs | Does |
| --- | --- | --- |
| `just install-observability` | server | Verifies both chart archives before any cluster call, creates `monitoring` and the Secret `monitoring/grafana-admin` (never overwritten), upgrades or installs the module release, waits for the CRDs, the operator's reconcile, both StatefulSets, their claims and the adapter, applies the layer's manifests, installs Grafana and waits until it reports a healthy database. Running it again changes no long-running pod. |
| `just uninstall-observability [--force] [--purge-data]` | server | Removes Grafana, the manifests, the module and `monitoring`. Refuses while OpenChoreo's `ClusterObservabilityPlane` exists unless `--force` (the core always creates one, so a normal removal needs it). Keeps the CRDs and the Prometheus and Alertmanager claims unless `--purge-data`. |
| `just verify-observability` | server | Read-only, one PASS, FAIL or SKIP line per item (see [Verification](#verification)). |
| `just test-observability` | server | Changes the cluster with throwaway objects and cleans up (see [Verification](#verification)). |
| `just verify-promql <set> [name=value …]` | server | Runs one check set and prints PASS or FAIL per check. |
| `just query-prometheus '<expr>'` | server | Runs one instant query and prints each series' labels and value. |
| `just show-grafana-password` | server | Prints the generated admin password, and nothing else. |
| `just open-grafana` | workstation | Opens the `grafana` tunnel: Grafana at <http://localhost:3000>. |
| `just check-observability` | anywhere, part of `just check` | The offline checks (see [Offline checks](#offline-checks)). |
| `just update-rollouts-dashboard` | workstation, needs the network | Re-vendors the Argo Rollouts dashboard at `ARGO_ROLLOUTS_VERSION` and prints its SHA-256 for `versions.env`. |

`just create-platform` runs `install-falco` after the policies, then `install-observability`, then
`install-falco` again, so Falco's forwarding finds the monitoring CRDs on its second run (see
[runtime security](runtime-security.md#forwarding-to-observability)).

## Metrics backend

OpenChoreo's `observability-metrics-prometheus` module 0.8.0 (the version OpenChoreo v1.3.3 pins)
is the platform's only Prometheus, only Prometheus Operator and only owner of the
`monitoring.coreos.com` CRDs. It is the Helm release `observability-metrics-prometheus` in
`openchoreo-observability-plane`; this layer owns it, and an install made by OpenChoreo's upstream
k3d script is upgraded in place to this layer's values.

- **Prometheus URL** (AnalysisTemplates, Grafana, other in-cluster consumers):
  `http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091`.
- **API server proxy path** (scripts on the server):
  `/api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/`.
- **Retention and storage:** 10 days, capped at 8 GiB, on a 10 GiB `local-path` volume, and a
  1 GiB volume for Alertmanager. Both claims outlive the StatefulSets, so a reinstall reuses the
  data.
- **Who may query it:** pods in `openchoreo-observability-plane`, `monitoring` and `argo-rollouts`.
  Nothing else reaches it, and it is never published on the host.

### Monitor conventions

- Prometheus selects every ServiceMonitor, PodMonitor, Probe, ScrapeConfig and PrometheusRule in
  every namespace, so a monitor needs no `release` label.
- Objects this repository applies outside Helm carry `app.kubernetes.io/managed-by: oss-platform`.
- Set `honorLabels: true` only for an exporter that reports metrics about other namespaces, such as
  the Argo Rollouts controller; otherwise Prometheus's own `namespace` label is the truth.
- A PodMonitor needs a container port the pod declares (`port` or `portNumber`). OpenChoreo's
  default component types render no container ports, so for those use a ServiceMonitor on the
  component's Service (named after the component, port named after the endpoint).
- Add a monitor only for a target you own: a second monitor for the same target doubles every
  series. `just check-observability` refuses a second monitor for the Argo Rollouts controller.

## Access

Grafana is the only UI of this layer. It is a NodePort on the port registry's `grafana` row
(node port 30030, published on the server's `127.0.0.1:3000` only, workstation port 3000):

```sh
just open-grafana                # tunnel, then open http://localhost:3000
just show-grafana-password       # sign in as admin with this
```

Prometheus and Alertmanager are not published and have no registry row: Prometheus has no
authentication and accepts remote writes. Query it with Grafana's Explore view (same data source,
behind the Grafana login) or from the command line:

```sh
just query-prometheus 'count by (namespace) (kube_pod_info)'
```

Inside the cluster, the NetworkPolicy `grafana-ingress`
([`networkpolicy-grafana.yaml`](../platform/observability/networkpolicy-grafana.yaml)) admits
only the platform Prometheus (its scrape) and addresses outside k3s's pod network (the k3d load
balancer that carries the tunnel, and the node) to Grafana's port. A pod in any other namespace is
refused, so it cannot lock `admin` with failed logins or read Grafana's `/metrics`.
`allow-prometheus-api` likewise admits only `monitoring` and `argo-rollouts` to Prometheus.

## Scrape access

OpenChoreo gives every component pod an ingress NetworkPolicy that admits its declared endpoints
from the same project and environment and from OpenChoreo's gateway. Prometheus matches none of
those rules, so it cannot scrape a component until the namespace also carries the scrape-access
policy `allow-prometheus-scrape`
([`scrape-access-networkpolicy.yaml`](../platform/observability/scrape-access-networkpolicy.yaml)).
It admits only the platform's Prometheus pods and selects only pods labelled
`openchoreo.dev/component`, which OpenChoreo already isolates, so it can never isolate a pod that
was open.

This layer never applies it. `add-progressive-delivery`'s component type renders it into every
namespace it deploys to, and team cells render the same canonical policy from
`add-team-tenancy`'s project type. A blocked scrape is never silent: the `platform` set's
`scrape-targets-down` fails while any target reports `up == 0`.

## Grafana

Grafana 13.3.2 runs in `monitoring` from the Grafana community chart 14.6.1, with the image and
the dashboard loader pinned by digest.

- **Password.** The install generates 32 random characters into `monitoring/grafana-admin` once
  per cluster and never changes them. Only `just show-grafana-password` prints it.
- **Login lockout.** Five failed logins for a user name within five minutes lock it for five
  minutes, counted even when the sixth password is right. Read-only recipes never send a wrong
  password. If a person locks `admin`, wait five minutes, or delete the Grafana pod: the attempts
  live in its database, which starts empty.
- **No persistence.** The database is an `emptyDir`. Each start provisions the data source and
  every dashboard from git and takes the password from the Secret, so a restart is harmless and
  nothing drifts. A dashboard made in the UI is lost on the next restart; ship it as code instead
  (below).
- **Read-only data source.** One data source, `Prometheus` with uid `prometheus`, the default,
  pointing at the Prometheus URL above. It cannot be edited in the UI.
- Anonymous access, sign-up, update checks, plugin installs and the news feed are off.

## Dashboards

Every dashboard is a ConfigMap that the loader watches:

- label `grafana_dashboard: "1"`;
- annotation `grafana_folder: <Folder>` (the folder Grafana shows it in);
- in `monitoring` (this layer) or `falco-system` (`add-runtime-security`); labelled ConfigMaps in
  any other namespace are ignored.

Provisioned dashboards cannot be saved from the UI or the API. To add one, put the JSON model
under the owning layer's folder with a unique `uid` and a `datasource` variable, render it into
a labelled ConfigMap in one of the two namespaces, and let `just verify-observability`'s
`dashboard-queries` item run every Prometheus target of it.

| Dashboard | uid | Folder | Source |
| --- | --- | --- | --- |
| Platform / Workload pods | `osp-workload-pods` | Platform | ours: pick an environment, optionally a team, then namespaces; namespace count, running pods, not-ready containers, restarts, pods by phase and by ReplicaSet (stable and canary side by side), CPU, memory and a pod table |
| Argo Rollouts | `9zNpieqik` | Delivery | `examples/dashboard.json` of Argo Rollouts v1.10.2, unmodified (Apache-2.0, attributed in [`NOTICE`](../NOTICE), pinned by SHA-256) |

Environment and team filtering use namespace labels (`openchoreo.dev/environment`,
`oss-platform.dev/team`), which kube-state-metrics exports in `kube_namespace_labels`.

## PromQL checks

[`promql-checks.yaml`](../platform/observability/promql-checks.yaml) holds named checks in sets.
Each check has a query that returns one value, an expectation `<op> <number>` (op one of
`==`, `!=`, `>`, `>=`, `<`, `<=`), and optionally a `window` and a `hint`. A set is polled in rounds
every 10 s until each check passes or its window (120 s by default, from the start of the set)
ends, so a whole set finishes within its longest window plus one round. No data, several series,
NaN and Prometheus errors fail.

| Set | Proves | Run by |
| --- | --- | --- |
| `platform` | Prometheus, the operator, kube-state-metrics, the kubelet and Grafana are scraped; no target is down; every metric family the dashboards use exists; the stack's working set is below 3 GiB | `just verify-observability`, `just test-observability` |
| `rollouts` | the Argo Rollouts controller is scraped, and `rollout_info` keeps the Rollout's own namespace | `add-progressive-delivery`, `add-capstone-demo` |
| `production` | namespaces labelled `openchoreo.dev/environment=production`, their running pods, Rollouts and canary Rollouts | `add-progressive-delivery`, `add-capstone-demo` |
| `teams` | namespaces labelled `oss-platform.dev/team=<team>` (needs `team=<name>`) | `just test-observability`, `add-team-tenancy` |

**Parameters.** `{{name}}` in a query or an expectation is filled from a `name=value` argument,
then from `OBS_PARAM_<NAME>` on the server, then from the file's `params` (a `null` default makes
the parameter required). Values must match `^[A-Za-z0-9_.:-]+$`.

```sh
just verify-promql platform
just verify-promql teams team=payments
just verify-promql production production_min_pods=4
```

**Transports.** By default the runner queries through Grafana's data source proxy with the
generated credentials, passed to curl on stdin, which also proves the data source. With
`PROMQL_VIA=apiserver` (set on the server, since delegation passes arguments but no environment)
it goes through the API server's service proxy straight to Prometheus. Neither starts a
port-forward. `just verify-observability` switches to the API server by itself when Grafana is
down.

**Adding a set.** A later layer adds its set to the same file, with checks named in kebab case
that are unique across sets; `just check-observability` validates the schema, parses every query
with promtool, and runs the synthetic cases in
[`tests/observability/promql/cases.yaml`](../tests/observability/promql/cases.yaml). Add a case
there for each new check.

### Cookbook

| Question | Query |
| --- | --- |
| Pods per namespace | `count by (namespace) (kube_pod_info)` |
| Targets that are down | `up == 0` |
| Namespaces of an environment | `kube_namespace_labels{label_openchoreo_dev_environment="production"}` |
| Running pods in production | `count((kube_pod_status_phase{phase="Running"} == 1) * on (namespace) group_left () max by (namespace) (kube_namespace_labels{label_openchoreo_dev_environment="production"}))` |
| Pods per ReplicaSet (stable and canary) | `count by (namespace, created_by_name) (kube_pod_info{created_by_kind="ReplicaSet"})` |
| Containers restarting | `increase(kube_pod_container_status_restarts_total[1h]) > 0` |
| Memory by pod | `sum by (namespace, pod) (container_memory_working_set_bytes{container!=""})` |
| Rollouts and their strategy | `rollout_info` |

## Argo Rollouts monitoring and the hand-off

This layer owns the ServiceMonitor `monitoring/argo-rollouts`, the dashboard ConfigMap
`monitoring/grafana-dashboard-argo-rollouts`, the dashboard's `NOTICE` entry,
`ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256` and the promtool pin. The ServiceMonitor exists before the
controller does and starts scraping `argo-rollouts-metrics` as soon as `add-progressive-delivery`
installs it. `honorLabels: true` keeps the Rollout's namespace on `rollout_info`; without it the
Argo Rollouts dashboard stays empty.

The `rollouts` and `production` sets need a production Rollout, which only
`add-progressive-delivery` creates. This change proves them offline: promtool evaluates the
shipped queries and the dashboard's panels over synthetic series (a production canary with stable
and canary ReplicaSets, a staging namespace that must not count, a Rollout scraped without
`honorLabels`, no production namespace at all). They are proved live by
`add-progressive-delivery`'s drill and by `add-capstone-demo`'s `grafana-production-pods` and
`rollouts-metrics` checks, which run `just verify-promql production` and
`just verify-promql rollouts` against the real Rollout.

## Verification

`just verify-observability` items, in order: `module-release` (one release of the module, no other
Prometheus chart), `single-operator`, `crds` (established, at the operator's version),
`workloads-ready`, `memory-limits`, `grafana-health`, `grafana-login` (the generated password
works, anonymous search is refused, the password is long and taken from the Secret),
`datasource`, `dashboards`, `dashboard-queries` (every Prometheus target of every dashboard
parses and runs), `adapter`, `objects-and-exposure`, `promql-platform`, `guardrail-fit` (no
environment label on the two namespaces, every container non-root) and `guardrail-audit` (SKIP
without Gatekeeper).

`just test-observability` steps: `default-password-refused` (the run's only failed login),
`provisioned-dashboard-read-only`, `dashboard-loader` (the copy in `monitoring` is loaded and
removed; only then is the same ConfigMap applied in `obs-selftest`, and it must not load within
90 s), `scrape-access` (an unlabelled PodMonitor behind a deny-all policy reports `up` 0 and fails
`scrape-targets-down`; the scrape-access template brings it to 1), `other-namespace-refused` (pods
in `obs-selftest` reach neither Prometheus nor Grafana), `team-visibility`, `idempotent-install`,
`provisioning-after-restart` and `selftest-target-removed` (once `obs-selftest` is deleted,
Prometheus scrapes no sample of its target for 30 s). It removes the namespace `obs-selftest` and its self-test dashboard
however it ends.

### Offline checks

`just check-observability`: `pins` (one promtool pin), `charts` (archive checksums),
`module-render` (including the Prometheus version promtool must match) and `grafana-render` (the
renders the install applies), `network-policies` (`allow-prometheus-api`, `grafana-ingress` and
the scrape-access template),
`registry` (no Prometheus or Alertmanager row, no port 9090, 9091 or 9093), `rollouts-monitor`,
`dashboards`, `promql-schema`, `promql-rules`, `promql-cases`, `single-stack` (no second
kube-prometheus-stack, Prometheus Operator chart or image outside this layer's folders),
`rollouts-ownership` and `bats` (this layer's tests, once the chart cache is warm).

## Footprint

Working set per container with the platform up and idle (2026-12-01, `just query-prometheus`),
against the requests and limits the renders set:

| Container | Working set | Memory request | Memory limit | Set by |
| --- | --- | --- | --- | --- |
| prometheus | 529 MiB | 512Mi | 2Gi | overlay |
| config-reloader (Prometheus) | 12 MiB | 32Mi | 64Mi | overlay (the operator's default is none) |
| alertmanager | 13 MiB | 100Mi | 200Mi | module |
| config-reloader (Alertmanager) | 12 MiB | 32Mi | 64Mi | overlay |
| prometheus-operator | 18 MiB | 30Mi | 60Mi | module |
| kube-state-metrics | 14 MiB | 64Mi | 256Mi | overlay |
| metrics-adapter | 8 MiB | 64Mi | 128Mi | module |
| grafana | 291 MiB | 256Mi | 1Gi | ours |
| grafana-sc-dashboard | 77 MiB | 64Mi | 128Mi | ours |
| **Total** | **about 0.95 GiB** | **about 1.13 GiB** | **about 3.9 GiB** | of 27 GiB |

The `platform` set's `stack-memory-gib` fails above 3 GiB. The operator uses 30 % of its limit,
well under the 70 % at which the overlay would raise it.

## Removal and rollback

- **Rollback:** `helm rollback observability-metrics-prometheus <revision> -n openchoreo-observability-plane`
  and `helm rollback grafana <revision> -n monitoring`; re-apply the previous commit's
  `scripts/observability/render-manifests.sh` output for the manifests. The data volumes are not
  touched.
- **Removal:** `just uninstall-observability --force`. OpenChoreo's portal then shows no metrics.
  The CRDs and claims stay; add `--purge-data` to delete the claims and their data.
- **Reinstall after removal:** `just install-observability`. Prometheus reuses its claim; for up to
  five minutes the previous pods' series stay inside the query lookback, which is why the `up`
  checks expect at least one target rather than exactly one.

## Known limits

- Prometheus keeps the module's `enableRemoteWriteReceiver: true`, so pods in `monitoring` and
  `argo-rollouts` could write samples. Prometheus is not published, and the platform is
  single-tenant; the upstream default is kept.
- The dashboard loader's ClusterRole can read ConfigMaps in every namespace, although it watches
  only two; it can read no Secret.
- `grafana-ingress` must admit the k3d load-balancer container, because the tunnel to the NodePort
  arrives from it. A pod can still connect to that container's address on the cluster's Docker
  network and come back to Grafana through it. Reaching Grafana that way needs the address and a
  deliberate detour; tenant egress policies (`add-team-tenancy`) are the place to close it.
- Alert routing, long-term storage and Grafana single sign-on through ThunderID are out of scope.

## Verified on

### 2026-12-01: spikes (tasks 1.2 to 1.7)

- Both chart archives pulled with Helm 4.3.2 on the workstation and on the server match their pins
  (`916446da…3d56858`, `1b6922e3…77b38f62`).
- The registry's `grafana` row is published on `127.0.0.1:3000` only (`docker port`:
  `30030/tcp -> 127.0.0.1:3000`); a throwaway probe on node port 30030 answered on loopback and not
  on the LAN address.
- The module installed with upstream defaults (revision 1), then the overlay upgrade took the same
  release to revision 2 with the same Prometheus claim (uid unchanged). With OpenChoreo's
  observability-plane policy and `allow-prometheus-api`: the API server proxy answers, the adapter
  stays Ready, both `reloader-web` targets are up, and the admission webhook rejected a
  PrometheusRule with a parse error while accepting a valid one.
- Grafana with these values: the loader started without `falco-system` and without a 403; a
  `grafana_folder` annotation created its folder; no plugin download in the logs; the distroless
  image runs with a read-only root filesystem; a data source proxy query returned `success`; five
  wrong passwords made the right one fail with 401, and deleting the pod cleared it.
- A development component's namespace and pods carry `openchoreo.dev/environment`, and
  `kube_namespace_labels` exposes it. With OpenChoreo's component policy in place, a ServiceMonitor
  target of that component reported `up` 0; 9 s after `allow-prometheus-scrape` was applied, `up` 1.
- The operator's config-reloader containers had no resources (now set by the overlay); the
  metrics adapter's pods carry only `app: metrics-adapter-prometheus` (now a layer selector).

### 2026-12-01: live verification (tasks 3 to 9)

- `PROMQL_VIA=apiserver just query-prometheus 'count by (namespace) (kube_pod_info)'` printed one
  line per namespace; `'sum(('` printed `invalid parameter "query": 1:6: parse error: unclosed left
  parenthesis` and exited 1; `just verify-promql nope` listed the sets and exited 2.
- Through the workstation tunnel: `/api/health` reported database `ok` and version `13.3.2`;
  anonymous `/api/search` got 401 and the generated password 200 from `/api/user`; both dashboards
  are in their folders; the dashboard's environment `development` lists exactly the two
  development namespaces.
- With Grafana scaled to zero (and 90 s for Prometheus to drop its target): FAIL for
  `workloads-ready`, `grafana-health`, `grafana-login`, `datasource`, `dashboards`,
  `dashboard-queries` and, through the API server, for `grafana-scraped` only; exit 1. Scaled back:
  15 passed.
- `just uninstall-observability` refused while the `ClusterObservabilityPlane` exists;
  `--force` removed the layer and kept both claims and the CRDs; `just install-observability`
  reused the same Prometheus claim and `just verify-observability` passed (after the `up` checks
  were relaxed, see [Removal and rollback](#removal-and-rollback)).

### 2026-12-01: bring-up from an empty cluster (tasks 10.1 and 10.5)

`just delete-cluster`, then `just create-platform` (cluster, OpenChoreo, Gatekeeper, policies,
observability) exited 0 in 24 minutes. Then `just verify-observability`: 15 passed, 0 failed;
`just verify-openchoreo`: 14 passed, 0 failed (its footprint item leaves this layer's pods to
`stack-memory-gib`); `just test-observability`: 8 passed, 0 failed, with no `obs-selftest`
namespace or dashboard left behind.

### 2026-12-01: review follow-ups (task 11)

- Spike for `grafana-ingress` on the live cluster: with the policy in place, `curl
  127.0.0.1:3000/api/health` on the server (through the k3d load balancer) and the API server proxy
  both answered; after the Grafana pod was deleted it became Ready again and Prometheus scraped
  the new pod (`up{job="grafana"}` 1). From a pod in a throwaway namespace,
  `grafana.monitoring.svc.cluster.local` and the node's port 30030 were refused, while the
  load-balancer container's own address answered (see Known limits). Without the policy, all
  three answered.
- `just install-observability` then applied `grafana-ingress` (field manager `oss-platform`) and
  `just verify-observability` reported 15 passed, 0 failed.
- The first `just test-observability` with the new step failed it: the reload that dropped the
  self-test job came 15 s after its last sample and Prometheus wrote no staleness marker, so an
  instant `up{job="obs-selftest/obs-selftest"}` still answered 1 three and a half minutes later,
  with no active target and no such job in the configuration. The step now asks for no sample in
  the last 30 s. The next run: 9 passed, 0 failed in 3 min 20 s, with no `obs-selftest` namespace
  or dashboard left behind, and `just verify-observability` 15 passed afterwards.
