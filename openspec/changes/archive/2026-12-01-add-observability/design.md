# Design: add observability

## Context

See `proposal.md` for the motivation and `specs/observability/spec.md` for the behaviour. This
section records only the facts that shape the design. Each fact was checked against the upstream
source, the published chart archives and a local `helm template` render of both charts at the
pinned versions.

**OpenChoreo's metrics module.** OpenChoreo v1.3.3 pins `observability-metrics-prometheus` 0.8.0
(`install/k3d/k3d-install.sh` on `release-v1.3`) and installs it with no values. The chart archive
is `oci://ghcr.io/openchoreo/helm-charts/observability-metrics-prometheus:0.8.0`, sha256
`916446da…3d56858`. It bundles kube-prometheus-stack 92.11.0, which brings:

- Prometheus Operator v0.94.1 and its CRDs, installed from the chart's `crds/` directory. Each CRD
  carries the annotation `operator.prometheus.io/version: 0.94.1` (no leading `v`, unlike the
  image tag).
- Prometheus `v3.15.1-distroless` and Alertmanager v0.34.1.
- kube-state-metrics v2.20.0.
- The OpenChoreo metrics adapter (`cr.openchoreo.dev/openchoreo/observability-metrics-prometheus-adapter:0.8.0`).
- The operator's admission webhook (enabled), with two certificate Jobs that run as Helm hooks on
  every install and upgrade.

Rendered with its default values, the module gives:

- **Prometheus.** A `Prometheus` resource `openchoreo-observability` in
  `openchoreo-observability-plane`. Its pods carry `app.kubernetes.io/name: prometheus` and
  `operator.prometheus.io/name: openchoreo-observability`. The operator creates
  `statefulset/prometheus-openchoreo-observability`. Helm returns before that StatefulSet exists,
  which is why upstream's script polls for it.
- **Service.** `openchoreo-observability-prometheus`: port 9091 maps to container port 9090, plus
  `reloader-web` 8081. All Services are ClusterIP.
- **Selectors.** `serviceMonitorSelector: {}` and `ruleSelector: {}`, but `podMonitorSelector`,
  `probeSelector` and `scrapeConfigSelector` still require `release: observability-metrics-prometheus`.
- **Switched off.** Grafana, `defaultRules`, node-exporter and the API server, etcd, scheduler,
  controller-manager, CoreDNS and kube-proxy monitors.
- **kube-state-metrics.** Collector `pods` only. Its allowlist is nine `kube_pod_*` metrics, and the
  pod labels allowlist holds the seven `openchoreo.dev/*` keys.
- **Scrape jobs** (job label values): `kubelet` (`/metrics`, `/metrics/cadvisor`, `/metrics/probes`),
  `kube-state-metrics`, `prometheus-operator`, `openchoreo-observability-prometheus` and
  `openchoreo-observability-alertmanager`.
- **Storage.** A 10 GiB PVC with retention `10d` / `8GiB`, and a 1 GiB PVC for Alertmanager. Both
  use the default StorageClass, k3s `local-path`, whose reclaim policy is `Delete`. The chart
  leaves the StatefulSets' `persistentVolumeClaimRetentionPolicy` unset, so Kubernetes' default
  (`whenDeleted: Retain`) keeps the PVCs when a StatefulSet is deleted.
- **Security context.** Every container is non-root: Prometheus and Alertmanager run as 1000, the
  operator and kube-state-metrics as 65534, the adapter as 10500 and the cert jobs as 2000.

**The adapter.** At start it exits until Prometheus answers, then serves `/healthz`, which checks
Prometheus. It calls the OpenChoreo observer lazily, so it runs with or without the
observability-plane core (`main.go` at module tag 0.8.0).

**The observability-plane core and its NetworkPolicy.** `add-openchoreo-core` (its D5) always
installs the core chart `openchoreo-observability-plane`, the OpenSearch logs and tracing modules,
the events collector and ClusterObservabilityPlane `default` into `openchoreo-observability-plane`.
It never installs the metrics module, and a check in that change enforces this. The core chart
sets `networkPolicy.enabled: true`. Its policy selects every pod in the namespace
(`podSelector: {}`), is ingress-only, and admits only same-namespace traffic, except for
`gateway-default` and `opentelemetry-collector`. k3s enforces NetworkPolicy through its embedded
kube-router. As shipped, neither Grafana in another namespace nor the Argo Rollouts controller could
reach Prometheus. The same namespace also holds pods this change does not own, such as Fluent Bit,
whose init container runs as root.

**OpenChoreo component NetworkPolicies** (`internal/networkpolicy/networkpolicy.go` at v1.3.3).
Every component gets an ingress policy on its pods. It admits declared endpoint ports from the same
namespace, from namespaces with the same control-plane namespace and environment labels, and from
pods labelled `openchoreo.dev/system-component` in any namespace (internal or external endpoints
only). Prometheus matches none of these, so it cannot scrape a component pod without an extra
allowance.

**Stock kube-prometheus-stack dashboards.** "Kubernetes / Compute Resources / Namespace (Pods)" and
its siblings query recording rules such as
`cluster:namespace:pod_cpu:active:kube_pod_container_resource_limits`, and metrics such as
`kube_resourcequota`. The module creates neither, so those dashboards would render empty.

**Argo Rollouts** v1.10.2 (pinned by `add-platform-foundation` as `ARGO_ROLLOUTS_VERSION`):

- Its `install.yaml` has the Service `argo-rollouts-metrics`, labelled
  `app.kubernetes.io/name: argo-rollouts-metrics`, port `metrics` 8090.
- `examples/dashboard.json` is identical at v1.10.1 and v1.10.2. It has sha256 `57566566…7251175e`,
  uid `9zNpieqik`, and a `datasource` variable, so it has no `__inputs`.
- Its panels filter on `job="argo-rollouts-metrics"` and on the Rollout's own `namespace` label.
  `rollout_info` carries `strategy` with the values `canary` and `blueGreen`. Without
  `honorLabels` the `namespace` label is overwritten and the dashboard stays empty, a pitfall the
  earlier lab build ran into.

**Grafana community chart** 14.6.1 (`oci://ghcr.io/grafana-community/helm-charts/grafana`,
sha256 `1b6922e3…77b38f62`):

- It ships Grafana 13.3.2 as `docker.io/grafana/grafana:13.3.2-distroless`, with index digest
  `sha256:d9425e70…a73c74f7`.
- Its dashboard loader is `quay.io/kiwigrid/k8s-sidecar:2.14.3`, with index digest
  `sha256:52d311dc…97ec0880`.
- It renders images as `<registry>/<repository>:<tag>@sha256:<image.sha>` (`templates/_pod.tpl`),
  so `image.sha` and `sidecar.image.sha` take the bare 64-character hex, without `sha256:`.
- The pod runs as 472 with a read-only root filesystem. The `init-chown-data` root container only
  appears when persistence is on.
- With `rbac.useExistingClusterRole`, the chart binds the given ClusterRole and creates no role of
  its own.
- Its ServiceMonitor always carries `release: <release name>` and sets `honorLabels: true`.

**Grafana 13.3.2 login protection** (`conf/defaults.ini`):
`brute_force_login_protection_max_attempts = 5` per user name within five minutes. A failed basic
authentication counts as an attempt, and a successful one does not reset the count. The attempts
are stored in Grafana's database, which is an `emptyDir` here, so a new pod starts with none.

**Contracts from the parallel changes** (read from their designs and specs on 2026-12-01). Task 1.1
only confirms the names.

| Interface | From | Used for |
|---|---|---|
| `versions.env` (`<TOOL>_VERSION`, `<TOOL>_SHA256_LINUX_AMD64`), `TOOLS_CHECK`; yq 4.54.3 already pinned | bootstrap-repository | Our pins; promtool joins `TOOLS_CHECK` |
| helm v4.3.2 in `TOOLS_CHECK` and `TOOLS_SERVER`; charts verified by archive sha256 in `~/.cache/oss-platform/charts/` | add-openchoreo-core | Offline renders and installs |
| Server recipes delegate through `scripts/on-server.sh`, which resolves the recipe's script; `check-justfile` enforces it. `check-tests` runs `bats --recursive tests` | bootstrap-repository | Script names (D16); `check-observability` re-runs our bats once its chart cache is warm (D12) |
| `just check` = `check-lint` + `check-tests` + one `check-<noun>` per layer | bootstrap-repository | `check-observability` |
| Port registry `platform/foundation/ports.tsv`: `grafana` 3000 → NodePort 30030 (default tunnel), owned by this change; no Prometheus or Alertmanager row (contract C2); k3d publishes each row on `127.0.0.1` | add-platform-foundation | Grafana's NodePort; the offline check that no Prometheus row appears (D5) |
| `just open-tunnels <name>` | add-platform-foundation | `open-grafana` |
| `scripts/lib/`: `load_versions`, `require_cluster`, `ensure_namespace` (label `app.kubernetes.io/managed-by=oss-platform`), `ensure_secret <ns> <name> <key>=<literal>\|<key>=@random …`, `secret_value`, `wait_for_deployments`, `report.sh` (`check`, `warn_check`, `report_exit`) | add-platform-foundation | Every script; verification output |
| Dedicated kubeconfig, context `k3d-oss-platform`; k3s `v1.36.6-k3s1`; `PROBE_IMAGE` (podinfo 6.17.0 by digest, non-root, serves `/metrics`, has curl) | add-platform-foundation | All kubectl calls; the test workload in `test-observability` |
| Observability-plane core, its NetworkPolicy and ClusterObservabilityPlane always installed; metrics module never installed there | add-openchoreo-core | D3, D9, uninstall guard |
| Guardrails scoped by namespace label `openchoreo.dev/environment`; production requires Rollouts | add-policy-guardrails | Our namespaces carry no such label; production workloads only come from `add-progressive-delivery` |
| OpenChoreo data-plane namespaces `dp-<ns>-<project>-<env>-<hash>`, labelled `openchoreo.dev/environment` | add-openchoreo-core, add-team-tenancy | `production` checks and the dashboard's environment variable |
| Team cells render this change's canonical `allow-prometheus-scrape` from the `team-project` type (later change), and team namespaces and cells carry `oss-platform.dev/team` | add-team-tenancy | The canonical file is the single source for both; the team label feeds the `teams` set |
| `install-falco` with `FALCO_FORWARDING=auto` creates a ServiceMonitor, a PrometheusRule and a dashboard ConfigMap in `falco-system` once the CRDs exist; `oss_platform_system_namespaces` lists platform namespaces | add-runtime-security | Loader reads `falco-system`; bring-up re-runs `install-falco` (D16); `monitoring` joins the list |
| Argo Rollouts v1.10.2 in `argo-rollouts`; a cluster-wide PodMonitor (port `http`); ClusterAnalysisTemplate `success-rate`; ClusterComponentType `rollout-service` | add-progressive-delivery | Our Prometheus URL, selectors and NetworkPolicy; it renders `allow-prometheus-scrape` (D9) |
| `docs/masterplan.drawio` page 2 "Platform by plane"; `just export-diagrams` | bootstrap-repository, add-capstone-demo | Relabelled observability boxes (task 10.4) |

## Goals / Non-Goals

**Goals:**

- One Prometheus, one operator and one CRD owner. A repository check stops anyone adding a second.
- Every behaviour in the spec can be proved without a person: offline in `just check`, live in
  `just verify-observability` (read-only) and `just test-observability` (changes the cluster, then
  cleans up). Behaviour that needs a production Rollout is proved offline here, with promtool over
  synthetic series, and live by the changes that create the Rollout.
- Grafana state is entirely in git. Restarting Grafana is harmless, and no click-ops can drift.
- Interfaces that later layers can rely on without reading this change's code: a Prometheus URL,
  monitor selection, a dashboard contract, scrape access and PromQL sets.

**Non-Goals:**

- Changing how OpenChoreo's portal shows metrics. It keeps working through the module's adapter.
- Alerting design: Alertmanager stays as the module configures it, routing only OpenChoreo alerts.
- High availability, remote write, long-term storage, multi-cluster topologies.
- Recording rules or the stock kube-prometheus-stack dashboards (see D7).

## Decisions

### D1. OpenChoreo's metrics module is the platform's only Prometheus

We install `observability-metrics-prometheus` 0.8.0 and treat it as the platform's metrics backend.
AnalysisTemplates, Grafana, the portal (through the adapter) and every verification query use it.

| Alternative | Why it lost |
|---|---|
| A second kube-prometheus-stack beside the module (the earlier lab build's approach) | Two operators would reconcile every ServiceMonitor and PrometheusRule. Helm skips CRDs that already exist, so the second release would silently run against the first one's CRD versions. It would scrape every kubelet twice and use about 1.5 GiB more memory. |
| Our own kube-prometheus-stack, with the module installed as `kube-prometheus-stack.enabled=false` | The adapter is hard-wired to `openchoreo-observability-prometheus.<ns>:9091` and to PrometheusRules in its own namespace. We would have to imitate OpenChoreo's names and follow its future changes by hand. |
| A plain Prometheus without the operator | No ServiceMonitor or PodMonitor model, which progressive delivery, runtime security and OpenChoreo's alert rules all use. |

We keep the module at 0.8.0, the version OpenChoreo v1.3.3 tests against. Its README lists 0.6.x
and later for v1.1.x and later, and 0.9.x exists, but only 0.8.0 is the tested pair for v1.3.3.

### D2. Module values overlay

File: `platform/observability/metrics-values.yaml`. Helm merges maps but replaces lists, so we
restate each upstream list in full and add our entries. `check-observability` proves that we kept a
superset (spec "The module's own metrics are kept").

```yaml
kube-prometheus-stack:
  prometheusOperator:
    admissionWebhooks:
      patch:
        resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {memory: 64Mi}}
    prometheusConfigReloader:                           # spike 1.7: the operator's default is none
      resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {memory: 64Mi}}
  prometheus:
    prometheusSpec:
      # The module empties serviceMonitor and rule selectors; empty the rest too,
      # so no monitor ever needs a `release` label.
      podMonitorSelectorNilUsesHelmValues: false
      podMonitorSelector: {}
      podMonitorNamespaceSelector: {}
      probeSelectorNilUsesHelmValues: false
      probeSelector: {}
      probeNamespaceSelector: {}
      scrapeConfigSelectorNilUsesHelmValues: false
      scrapeConfigSelector: {}
      scrapeConfigNamespaceSelector: {}
      resources: {requests: {cpu: 200m, memory: 512Mi}, limits: {memory: 2Gi}}
  kube-state-metrics:
    collectors: [pods, namespaces]                      # upstream: [pods]
    metricAllowlist:                                    # upstream nine, plus three
      - kube_pod_completion_time
      - kube_pod_container_resource_limits
      - kube_pod_container_resource_requests
      - kube_pod_info
      - kube_pod_init_container_resource_limits
      - kube_pod_init_container_resource_requests
      - kube_pod_labels
      - kube_pod_start_time
      - kube_pod_status_phase
      - kube_pod_container_status_ready                 # added: not-ready panel
      - kube_pod_container_status_restarts_total        # added: restarts panel, canary crash loops
      - kube_namespace_labels                           # added: environment and team of a namespace
    metricLabelsAllowlist:
      - pods=[openchoreo.dev/component-uid,openchoreo.dev/project-uid,openchoreo.dev/environment-uid,openchoreo.dev/namespace,openchoreo.dev/component,openchoreo.dev/project,openchoreo.dev/environment]
      - namespaces=[openchoreo.dev/environment,openchoreo.dev/project,openchoreo.dev/control-plane,oss-platform.dev/team]
    resources: {requests: {cpu: 20m, memory: 64Mi}, limits: {memory: 256Mi}}
```

A local render with this overlay (without the team key, which only extends the same list) confirmed
the effects:

- the selectors are empty;
- the kube-state-metrics arguments are `--resources=pods,namespaces`, and the allowlists come
  through;
- the kube-state-metrics ClusterRole gains `namespaces` list and watch;
- both cert-gen jobs get the resources;
- the operator runs with `--config-reloader-memory-request=32Mi` and
  `--config-reloader-memory-limit=64Mi`, which it puts on the config-reloader containers it adds to
  the Prometheus and Alertmanager pods. Spike 1.7 found that operator v0.94.1's default for them is
  no requests and no limits, which the footprint requirement does not allow.

We keep retention (`10d` / `8GiB` on 10 GiB) and every other upstream value. Namespace labels, not
pod labels, drive environment and team filtering. `add-policy-guardrails` and `add-team-tenancy`
already rely on namespace labels, while pod labels depend on how each ComponentType renders its pod
template (spike 1.6). kube-state-metrics exposes `oss-platform.dev/team` as
`label_oss_platform_dev_team`.

### D3. This layer owns the module release; takeover is an upgrade

`install-observability` always runs
`helm upgrade --install observability-metrics-prometheus <verified archive> -n openchoreo-observability-plane -f platform/observability/metrics-values.yaml`.
Nothing else in the repository installs or upgrades this release: `add-openchoreo-core` never
references the chart, and D12 item 9 fails on any other reference. The only way a release can
already exist is an install made with OpenChoreo's upstream k3d script. In that case the command is
an in-place upgrade to our values. Without `--reuse-values`, Helm takes the chart defaults plus our
overlay, which is exactly the intended state. The ADR records this ownership.

We do not install the observability-plane core. `add-openchoreo-core` installs it with its ThunderID
clients, OpenBao secrets and gateway wiring, and the core finds our Prometheus through the module
adapter, with no change here.

### D4. Grafana is a separate release in `monitoring`

Chart `grafana` 14.6.1 from `oci://ghcr.io/grafana-community/helm-charts`, release `grafana`,
namespace `monitoring`. File `platform/observability/grafana-values.yaml` holds the static values:

```yaml
fullnameOverride: grafana
testFramework: {enabled: false}
persistence: {enabled: false}          # D6: state is git; the emptyDir DB is rebuilt each start
initChownData: {enabled: false}        # the only root container in the chart
admin: {existingSecret: grafana-admin, userKey: admin-user, passwordKey: admin-password}
service: {type: NodePort, port: 80}    # nodePort set from the port registry (D5)
serviceMonitor: {enabled: true, interval: 30s}   # the chart adds `release: grafana`; no label is needed
resources: {requests: {cpu: 100m, memory: 256Mi}, limits: {memory: 1Gi}}   # spike 1.5 and task 9.8 measure it
rbac: {create: true, namespaced: false, useExistingClusterRole: grafana-dashboard-reader}
datasources:
  datasources.yaml:
    apiVersion: 1
    datasources:
      - name: Prometheus
        uid: prometheus
        type: prometheus
        access: proxy
        url: http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091
        isDefault: true
        editable: false
        jsonData: {timeInterval: 30s}
sidecar:
  resources: {requests: {cpu: 20m, memory: 64Mi}, limits: {memory: 128Mi}}
  dashboards:
    enabled: true
    label: grafana_dashboard
    labelValue: "1"
    searchNamespace: [monitoring, falco-system]
    resource: configmap
    folderAnnotation: grafana_folder
    provider: {foldersFromFilesStructure: true, allowUiUpdates: false, disableDelete: false}
grafana.ini:
  analytics: {check_for_updates: false, check_for_plugin_updates: false, reporting_enabled: false, feedback_links_enabled: false}
  plugins: {preinstall_disabled: true}
  news: {news_feed_enabled: false}
  users: {allow_sign_up: false}
  auth.anonymous: {enabled: false}
  security: {disable_gravatar: true, cookie_samesite: strict}
```

The install script passes the values that come from elsewhere:

- `service.nodePort` comes from the port registry.
- `grafana.ini.server.root_url` is `http://localhost:<workstation port>`.
- `image.tag` is `${GRAFANA_VERSION}-distroless` and `image.sha` is
  `${GRAFANA_IMAGE_DIGEST#sha256:}`, the bare hex the chart expects.
- `sidecar.image.tag` is `${GRAFANA_SIDECAR_VERSION}` and `sidecar.image.sha` is
  `${GRAFANA_SIDECAR_IMAGE_DIGEST#sha256:}`.

`render_grafana` in `scripts/observability/lib.sh` builds the same arguments, so the offline check
renders exactly what the install applies. Passing the prefixed value would render
`…@sha256:sha256:…` and the pod would fail with `InvalidImageName`. D12 item 4 matches the whole
image reference, so that mistake fails offline.

`grafana-dashboard-reader` is our ClusterRole: `configmaps` get, list and watch, and nothing else.
The chart binds it to the Grafana service account. The chart's own role would also grant Secrets.
A local render of these values confirmed the following:

- one Deployment;
- images `docker.io/grafana/grafana:13.3.2-distroless@sha256:d9425e70…` and
  `quay.io/kiwigrid/k8s-sidecar:2.14.3@sha256:52d311dc…` when the bare hex is passed;
- the loader's `NAMESPACE` set to the listed namespaces, comma-separated;
- a ClusterRoleBinding to `grafana-dashboard-reader`, and no ClusterRole or Role from the chart;
- no init container and no test pod;
- `GF_SECURITY_ADMIN_PASSWORD` from the Secret;
- a NodePort Service;
- a ServiceMonitor with job `grafana`.

`searchNamespace` lists only namespaces with a planned producer: `monitoring` (this change) and
`falco-system` (`add-runtime-security`'s forwarding). `argo-rollouts` is not listed, because the
Argo Rollouts dashboard is shipped from `monitoring` (D8).

| Alternative | Why it lost |
|---|---|
| Turn on the Grafana that is bundled in the module (`kube-prometheus-stack.grafana.enabled`) | Grafana's lifecycle would be tied to OpenChoreo's module release and its upstream defaults (sidecars off, `admin`/`admin`). Its pod would sit in a namespace whose NetworkPolicy blocks NodePort traffic. |
| Grafana inside `openchoreo-observability-plane` | Same NetworkPolicy problem, and we would mix our objects into OpenChoreo's namespace. |
| Grafana Operator | A second operator and CRD set, only to manage one instance. |
| Import dashboards through the Grafana API after start (the earlier lab build's approach) | Imported dashboards are click-ops state. A pod restart without persistence loses them, and with persistence they drift from git. |
| A Grafana persistent volume | Needs the root `init-chown-data` container. The admin password in the database would then drift from the Secret after the first start. |

### D5. Access: only Grafana is published

Grafana's Service is a NodePort on the registry's `grafana` node port: server port 3000, node port
30030, workstation port 3000, URL `http://localhost:3000`. k3d publishes it only on
`127.0.0.1:3000` on the server. The recipe `open-grafana` is `just open-tunnels grafana`. Scripts on
the server reach Grafana at `http://127.0.0.1:<server port>`. Unauthenticated health checks use the
Kubernetes API service proxy instead, so `install-observability` does not depend on the host port.

Prometheus and Alertmanager are not published. Every Service of the module stays ClusterIP. People
query Prometheus through Grafana's Explore view (same data source, behind the Grafana login) or with
`just query-prometheus`; scripts use the PromQL runner (D10). The foundation's registry has no
`prometheus` or `alertmanager` row (its contract C2), so nothing is published or tunnelled for
them; `check-observability` fails if such a row, or any registry row pointing at port 9090, 9091
or 9093, appears. `docs/access.md` is regenerated from the registry.

| Alternative | Why it lost |
|---|---|
| A NodePort for Prometheus (and Alertmanager) with its own registry row | Prometheus has no authentication and the module enables its remote-write receiver, so anyone on the server could read or write samples. NodePort traffic reaches the pod from the k3d load-balancer container, which is not a local-node source, so the NetworkPolicy would need an `ipBlock` for the whole k3d network. |
| A remote `kubectl port-forward` per session (the earlier lab build) | Dies on every Grafana restart and outlives ssh sessions. The plan and the foundation rule this pattern out. |
| An HTTPRoute on OpenChoreo's gateway (8180) | Couples Grafana to OpenChoreo's gateway and hostnames for no gain, since the tunnel is needed anyway. |

### D6. Credentials and state

`install-observability.sh` calls the foundation's helper:

```sh
ensure_secret monitoring grafana-admin admin-user=admin admin-password=@random
```

The helper creates the namespace through `ensure_namespace`, never overwrites, and passes values on
standard input. Grafana has no persistence, so each start creates a fresh SQLite database from the
provisioning files and sets the admin password from the Secret. The Secret is therefore always the
truth. This is level-triggered by construction.

`show-grafana-password` is `secret_value monitoring grafana-admin admin-password`, which prints only
the value. The PromQL runner reads the password the same way and passes credentials to `curl`
through `--config -` on standard input, so they never appear in a process's arguments.

Because five failed logins lock the `admin` user for five minutes (Context), no read-only recipe
ever sends a wrong password. `verify-observability` proves that the default password is gone with
static facts instead (D11 item 7). The one live `admin:admin` probe runs in `test-observability`,
once per run, before that test restarts Grafana, which clears the attempt table.

### D7. Dashboards as code

All dashboards are ConfigMaps labelled `grafana_dashboard: "1"`, with the annotation
`grafana_folder: <Folder>`. The loader watches `monitoring` and `falco-system`.

Two dashboards ship here. `scripts/observability/render-manifests.sh` turns each into a ConfigMap
in `monitoring` with yq `load_str`, so there is no kustomize dependency.

1. **`platform/observability/dashboards/workload-pods.json`**: "Platform / Workload pods", uid
   `osp-workload-pods`, folder `Platform`. It is ours and MIT, like the repository. The JSON model
   uses `schemaVersion` 41, refresh 30s and a default range of the last 30 minutes.
   - Variables:
     - `datasource`: type datasource, query `prometheus`.
     - `environment`: `label_values(kube_namespace_labels, label_openchoreo_dev_environment)`,
       include All with all value `.*`, default `production`.
     - `team`: `label_values(kube_namespace_labels, label_oss_platform_dev_team)`, include All
       with all value `.*`, default All. Namespaces without a team match All.
     - `namespace`: `label_values(kube_namespace_labels{label_openchoreo_dev_environment=~"$environment",label_oss_platform_dev_team=~"$team"}, namespace)`,
       multi, include All with no custom all value, so All expands to the listed namespaces only.
   - Panels. Every query filters `namespace=~"$namespace"` and uses `$__rate_interval`.

     | Panel | Type | Query |
     |---|---|---|
     | Namespaces | stat | `count(kube_namespace_labels{namespace=~"$namespace"}) or vector(0)` |
     | Running pods | stat | `count(kube_pod_status_phase{namespace=~"$namespace",phase="Running"} == 1) or vector(0)` |
     | Containers not ready | stat | `count(kube_pod_container_status_ready{namespace=~"$namespace"} == 0) or vector(0)` |
     | Restarts (1h) | stat | `sum(increase(kube_pod_container_status_restarts_total{namespace=~"$namespace"}[1h])) or vector(0)` |
     | Pods by phase | time series | `sum by (phase) (kube_pod_status_phase{namespace=~"$namespace"} == 1)` |
     | Pods by ReplicaSet (stable and canary) | time series | `count by (namespace, created_by_name) (kube_pod_info{namespace=~"$namespace",created_by_kind="ReplicaSet"})` |
     | CPU by pod | time series | `sum by (namespace, pod) (rate(container_cpu_usage_seconds_total{namespace=~"$namespace",container!=""}[$__rate_interval]))` |
     | Memory by pod | time series | `sum by (namespace, pod) (container_memory_working_set_bytes{namespace=~"$namespace",container!=""})` |
     | Pods | table | `max by (namespace, pod, created_by_kind, created_by_name, node) (kube_pod_info{namespace=~"$namespace"})` |

     A Rollout's ReplicaSets are named `<rollout>-<pod-template-hash>`, so the ReplicaSet panel
     shows stable and canary side by side with no extra label. The Namespaces panel serves the
     course's integration exercise: onboarding a new team raises it by one.
2. **`platform/observability/dashboards/argo-rollouts.json`**: `examples/dashboard.json` from Argo
   Rollouts at `ARGO_ROLLOUTS_VERSION`, byte for byte, folder `Delivery`. Licence handling:
   - `NOTICE` names the file, the source URL with the tag, "Copyright The Argo Authors" and
     Apache-2.0.
   - `LICENSES/Apache-2.0.txt` holds the licence text, as Apache-2.0 section 4 requires.
   - `just update-rollouts-dashboard` fetches the file again at the pinned tag and prints its
     sha256 for `versions.env` (`ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256`). `check-observability`
     compares the vendored file with the pin.

| Alternative | Why it lost |
|---|---|
| The stock "Kubernetes / Compute Resources / Namespace (Pods)" (the course's choice) | Empty here: it needs `defaultRules` recording rules and kube-state-metrics metrics that the module leaves out. Enabling them would add hundreds of rules to OpenChoreo's release for one dashboard. |
| Fetch the Argo dashboard at install time | It would need the network at every install, and no reviewer would see the file. Vendoring with a pinned sha256 is reproducible and auditable. |
| Edit the Argo dashboard (for example the datasource) | Not needed, because it already uses a `datasource` variable. An unmodified file keeps the licence position and its updates simple. |
| Loader searches all namespaces | Any tenant could inject dashboards, and the loader would need cluster-wide reach for no benefit. The two platform namespaces cover every planned producer. |

The cost of the chosen design is a ClusterRole that can read ConfigMaps cluster-wide, although the
loader only watches two namespaces. Per-namespace RoleBindings would make the loader fail on any
listed namespace that is missing or unbound. We accept it because no Secrets are readable (spec
"Loader cannot read Secrets").

### D8. Argo Rollouts metrics and dashboard: owned here, before the controller exists

File `platform/observability/servicemonitor-argo-rollouts.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: argo-rollouts
  namespace: monitoring
  labels: {app.kubernetes.io/managed-by: oss-platform}
spec:
  namespaceSelector: {matchNames: [argo-rollouts]}
  selector: {matchLabels: {app.kubernetes.io/name: argo-rollouts-metrics}}
  endpoints:
    - port: metrics
      interval: 30s
      honorLabels: true      # keep the Rollout's namespace label (empty dashboard otherwise)
```

It lives in `monitoring` because `argo-rollouts` does not exist yet when this layer is installed.
The job label defaults to the Service name, `argo-rollouts-metrics`, which is what the dashboard
filters on.

**Ownership is fixed.** This change is the only owner of `monitoring/argo-rollouts` (the
ServiceMonitor), `monitoring/grafana-dashboard-argo-rollouts` (the dashboard ConfigMap), the
`NOTICE` entry for the dashboard, `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256` and the promtool pin.
This follows the plan's architecture ("Observability: … Rollouts ServiceMonitor + dashboard").
`add-progressive-delivery` verifies them with `just verify-promql rollouts` and must not ship
copies (proposal, "Required edits in other changes"). A second ServiceMonitor would create a second
scrape pool whose targets get identical label sets, which causes duplicate-sample errors that
`up` does not show. A second ConfigMap with uid `9zNpieqik` would be a provisioning conflict. D12
item 10 makes both mistakes fail `just check`.

### D9. Network access to and from Prometheus

`platform/observability/networkpolicy-prometheus-api.yaml` is additive. NetworkPolicies are a
union, so it only widens what the observability-plane policy allows:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-prometheus-api
  namespace: openchoreo-observability-plane
  labels: {app.kubernetes.io/managed-by: oss-platform}
spec:
  podSelector:
    matchLabels: {app.kubernetes.io/name: prometheus, operator.prometheus.io/name: openchoreo-observability}
  policyTypes: [Ingress]
  ingress:
    - from: [{podSelector: {}}]          # same namespace, any port (adapter, self-scrape of reloader-web 8081)
    - from:
        - namespaceSelector:
            matchExpressions:
              - {key: kubernetes.io/metadata.name, operator: In, values: [monitoring, argo-rollouts]}
      ports: [{protocol: TCP, port: 9090}]   # Grafana queries, AnalysisRuns
```

The same-namespace rule repeats what the core's policy allows, so Prometheus keeps the adapter and
the `reloader-web` self-scrape even if the core is reinstalled with a different policy. Kubelet
probes and the API server proxy come from the node itself, and kube-router accepts traffic from the
local node. The API server also calls the operator's admission webhook (pod port 10250) whenever a
PrometheusRule is created, for example by Falco's forwarding. Spike 1.4 proves all three paths.

**Grafana ingress** (`platform/observability/networkpolicy-grafana.yaml`, added after review).
Without it any pod in the cluster, tenant pods of later layers included, could reach
`grafana.monitoring.svc:80`. Five wrong passwords lock `admin` for five minutes (D6), so one pod
could keep operators, the Grafana transport and the loader's reload out indefinitely, and it could
read Grafana's unauthenticated `/metrics`. The policy isolates the Grafana pod and admits TCP 3000
from two sources only:

```yaml
spec:
  podSelector:
    matchLabels: {app.kubernetes.io/name: grafana}
  policyTypes: [Ingress]
  ingress:
    - from:   # the platform Prometheus scrapes /metrics
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: openchoreo-observability-plane}}
          podSelector: {matchLabels: {app.kubernetes.io/name: prometheus, operator.prometheus.io/name: openchoreo-observability}}
      ports: [{protocol: TCP, port: 3000}]
    - from:   # outside k3s's pod network: the k3d load balancer (the tunnel) and the node
        - ipBlock: {cidr: 0.0.0.0/0, except: [10.42.0.0/16]}
      ports: [{protocol: TCP, port: 3000}]
```

NodePort traffic reaches the pod from the k3d load-balancer container (see D5), so the second rule
must admit it. Its address is on the Docker network, which Docker chooses per cluster, so the rule
names what to refuse instead: k3s's default cluster CIDR, which the foundation keeps
(`check-observability` fails if `k3d-config.yaml` sets `--cluster-cidr`). Kubelet probes and the
API server proxy come from the node, which kube-router admits anyway. The dashboard loader reloads
Grafana over localhost, which no NetworkPolicy filters. A live spike confirmed the tunnel, the API
server proxy, the probes after a pod restart and the Prometheus scrape all keep working, and that a
pod in another namespace gets "connection refused" from the Service and from the node port. A pod
can still reach the load-balancer container's own address on the Docker network and come back
through it; `docs/observability.md` lists this under Known limits, and tenant egress policies
(`add-team-tenancy`) are the place to close it.

**Scrape access** (`platform/observability/scrape-access-networkpolicy.yaml`, no namespace). This is
the policy that namespaces add when OpenChoreo isolates their pods:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-prometheus-scrape}
spec:
  podSelector: {matchExpressions: [{key: openchoreo.dev/component, operator: Exists}]}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: openchoreo-observability-plane}}
          podSelector: {matchLabels: {app.kubernetes.io/name: prometheus, operator.prometheus.io/name: openchoreo-observability}}
```

OpenChoreo gives every component pod an ingress policy that Prometheus does not match (Context).
Selecting only those pods means the allowance can never isolate a pod that was open. The consumers
are named:

- `add-progressive-delivery`'s ClusterComponentType `rollout-service` renders this object into
  every namespace it deploys to. Without it, its PodMonitor gets no samples from production pods,
  the NaN-safe analysis query returns its fallback, and auto-rollback never fires.
- Team cells (`add-team-tenancy`, a later change) render this same canonical policy, verbatim,
  from their `team-project` type, so team cells and `rollout-service` namespaces admit exactly the
  Prometheus pods.

A blocked scrape is never silent: the `platform` set's check `scrape-targets-down` fails while any
target reports `up == 0` (D10), and `test-observability` proves both the failure and the fix (D11).

| Alternative | Why it lost |
|---|---|
| Label the Prometheus pods `openchoreo.dev/system-component` (through `prometheusSpec.podMetadata`) so OpenChoreo's own rule admits them | Borrows a label OpenChoreo reserves for its gateway. It only opens internal and external endpoint ports, not project-only ones, and it would silently change if OpenChoreo changes the rule. |
| A ServiceMonitor or PodMonitor per namespace, with no network change | Does not help: the block is at the network, not at selection. |
| Our own controller that adds the policy to every `dp-*` namespace | A new component to run for something a component type can render. |

### D10. PromQL checks: file format and runner

File `platform/observability/promql-checks.yaml`:

```yaml
version: 1
defaults: {window: 120s, interval: 10s}
params:                      # overridable as name=value arguments or OBS_PARAM_<NAME>; values match ^[A-Za-z0-9_.:-]+$
  production_environment: production
  production_min_pods: "1"
  team: null                 # no default: the teams set needs team=<name>
sets:
  platform:
    - {name: prometheus-up, query: 'sum(up{namespace="openchoreo-observability-plane",job="openchoreo-observability-prometheus"})', expect: ">= 1"}
    - {name: operator-up, query: 'sum(up{job="prometheus-operator"})', expect: ">= 1"}
    - {name: kube-state-metrics-up, query: 'sum(up{job="kube-state-metrics"})', expect: ">= 1"}
    - {name: kubelet-cadvisor-up, query: 'sum(up{job="kubelet",metrics_path="/metrics/cadvisor"})', expect: ">= 1"}
    - {name: grafana-scraped, query: 'sum(up{job="grafana",namespace="monitoring"})', expect: ">= 1"}
    - name: scrape-targets-down
      query: 'count(up == 0) or vector(0)'
      expect: "== 0"
      hint: "run just query-prometheus 'up == 0' to list the targets"
    - {name: pod-info, query: 'count(kube_pod_info)', expect: "> 0"}
    - {name: pod-phase, query: 'count(kube_pod_status_phase)', expect: "> 0"}
    - {name: container-ready, query: 'count(kube_pod_container_status_ready)', expect: "> 0"}
    - {name: container-restarts, query: 'count(kube_pod_container_status_restarts_total)', expect: "> 0"}
    - {name: namespace-labels, query: 'count(kube_namespace_labels)', expect: "> 0"}
    - {name: container-cpu, query: 'count(container_cpu_usage_seconds_total{container!=""})', expect: "> 0"}
    - {name: container-memory, query: 'count(container_memory_working_set_bytes{container!=""})', expect: "> 0"}
    - name: stack-memory-gib
      query: >-
        sum(container_memory_working_set_bytes{container!="",namespace=~"openchoreo-observability-plane|monitoring",
        pod=~"(prometheus|alertmanager)-openchoreo-observability-.*|prometheus-operator-.*|kube-state-metrics-.*|metrics-adapter-prometheus-.*|grafana-.*"}) / 2^30
      expect: "< 3"
  rollouts:
    - {name: argo-rollouts-up, query: 'sum(up{job="argo-rollouts-metrics"})', expect: ">= 1"}
    - {name: rollout-info-own-namespace, query: 'count(rollout_info{namespace!="argo-rollouts"})', expect: ">= 1"}
  production:
    - name: production-namespaces
      query: 'count(kube_namespace_labels{label_openchoreo_dev_environment="{{production_environment}}"})'
      expect: ">= 1"
    - name: production-pods-running
      query: >-
        count((kube_pod_status_phase{phase="Running"} == 1)
        * on (namespace) group_left () max by (namespace) (kube_namespace_labels{label_openchoreo_dev_environment="{{production_environment}}"}))
      expect: ">= {{production_min_pods}}"
    - name: production-rollouts
      query: >-
        count(rollout_info * on (namespace) group_left ()
        max by (namespace) (kube_namespace_labels{label_openchoreo_dev_environment="{{production_environment}}"}))
      expect: ">= 1"
    - name: production-canary-rollouts
      query: >-
        count(rollout_info{strategy="canary"} * on (namespace) group_left ()
        max by (namespace) (kube_namespace_labels{label_openchoreo_dev_environment="{{production_environment}}"}))
      expect: ">= 1"
  teams:
    - {name: team-namespaces, query: 'count(kube_namespace_labels{label_oss_platform_dev_team="{{team}}"})', expect: ">= 1"}
```

`expect` is `<op> <number>`, where op is one of `== != > >= < <=`. Comparison is numeric (awk). `NaN`
always fails. `hint` is optional and printed after a `FAIL` line.

The `up` checks expect at least one target, not exactly one (changed during the build, task 9.7):
after a reinstall that reuses Prometheus's volume, the previous pods' series stay inside the
5-minute query lookback, because Prometheus was not running to mark them stale, so
`sum(up{job="prometheus-operator"})` read 2 for a few minutes. "Exactly one operator" is proved
from the API by `verify-observability`'s `single-operator` item, and a second Argo Rollouts monitor
by D12 item 10. The shipped `stack-memory-gib` query is the same selection written as an `or` of
per-namespace selectors, so no line of the file is longer than the YAML lint allows.

**Runner.** `scripts/observability/promql.sh` (bash and yq) takes these commands:

- `query [--via grafana|apiserver] EXPR`: prints one line per series, `<labels as JSON>\t<value>`.
  A Prometheus error is printed and exits 1.
- `check [--via …] SET [name=value …]`: runs the set and prints, in file order, `PASS  <name>  <value>` or
  `FAIL  <name>  <value|no data|ambiguous result|NaN|error: …>  (expected <expect>)`. It exits 0
  only when all pass, 1 on any failure, and 2 for an unknown set, a missing required parameter
  (naming it) or bad usage. With an unknown set it lists the sets.
- `list`: prints the sets and check names.

**Polling.** The checks of a set are polled together in rounds, every `interval`. Each round re-runs
only the checks that have not passed yet. A check's result is final once it passes or once its
`window` has elapsed since the set started. So a whole set takes at most its longest window plus
one round, about 130 s, even on a broken cluster. `OBS_WINDOW` (seconds) overrides every window,
which the tests use to fail fast.

The transport is chosen by `--via`, defaulting to `$PROMQL_VIA`, then `grafana`:

- **`grafana`**: `GET http://127.0.0.1:<grafana server port>/api/datasources/proxy/uid/prometheus/api/v1/query?query=…`,
  the same path the earlier lab build used. Spike 1.5 confirms it on Grafana 13; the recorded
  fallback is `POST /api/ds/query`. The credentials come from `secret_value` and reach curl on
  standard input.
- **`apiserver`**:
  `kubectl get --raw /api/v1/namespaces/openchoreo-observability-plane/services/http:openchoreo-observability-prometheus:9091/proxy/api/v1/query?query=…`.
  It needs no credentials beyond the kubeconfig. kubectl hides the body of a non-2xx answer ("the
  server rejected our request for an unknown reason"), so on a failure the runner repeats the
  request once with `-v=8` and reads Prometheus's error from the logged response body.

Parameters come from `name=value` arguments first, then from `OBS_PARAM_<NAME>` in the environment,
then from the file. Arguments are the form to use from the workstation, because delegation to the
server passes recipe arguments but no workstation environment. The query is URL-encoded with yq's
`@uri`. Parameters are replaced as `{{name}}` before encoding, with values checked against the
safe pattern. There is no `eval` and no `envsubst`.

### D11. Live verification and live tests

**This layer's pods.** Several checks must ignore pods of other layers that share
`openchoreo-observability-plane` (the observer, OpenSearch, Fluent Bit, collectors). `lib.sh`
defines the layer's pods as the union of these label selectors, each scoped to one namespace:

- `app.kubernetes.io/instance in (observability-metrics-prometheus)` in `openchoreo-observability-plane`
  and `app.kubernetes.io/instance in (grafana)` in `monitoring`: the Helm releases' Deployments and
  Jobs;
- `app.kubernetes.io/managed-by=prometheus-operator,app.kubernetes.io/instance=openchoreo-observability`
  in `openchoreo-observability-plane`: the operator-created Prometheus and Alertmanager pods;
- `app=metrics-adapter-prometheus` in `openchoreo-observability-plane`: the metrics adapter, whose
  chart template sets only that label (no `app.kubernetes.io/instance`) and offers no value to add
  one.

Each selector is scoped to its namespace, so a pod labelled `app.kubernetes.io/instance=grafana`
elsewhere is never counted. D12 item 3 asserts offline that every rendered Deployment and Job pod
template matches one of them. Spike 1.7 recorded the labels of every running pod of the layer:
the render showed the adapter's missing instance label, which is why the third selector exists,
and the live listing confirmed the selectors cover the layer and nothing else. "Long-running pods" are those owned by a ReplicaSet or StatefulSet; the
certificate Jobs re-run as Helm hooks on every upgrade and are excluded from restart comparisons.

**`verify-observability`** (`scripts/observability/verify-observability.sh`) is read-only. It reports
one line per item through the foundation's `report.sh`, whose `skip_check <name> <reason>` and
`VERIFY_ROWS` rows (add-platform-foundation D11) match the `skip` status that
`add-capstone-demo`'s registry accepts. The check names below are the ones the
capstone layer registry declares.

1. `module-release`: exactly one release of the module chart, at the pinned version, and no
   release of a `kube-prometheus-stack` or `prometheus-operator` chart anywhere.
2. `single-operator`: exactly one Deployment in the cluster runs a `prometheus-operator` image, and
   exactly one `Prometheus` resource exists.
3. `crds`: every `monitoring.coreos.com` CRD is established, and its
   `operator.prometheus.io/version` equals the operator image tag with a leading `v` removed.
4. `workloads-ready`: the operator, kube-state-metrics, adapter and Grafana Deployments have every
   replica of at least one available (a Deployment scaled to zero still reports `Available`, so the
   replicas are counted); both StatefulSets are ready; their PVCs are Bound.
5. `memory-limits`: every container of this layer's pods has a memory request and limit.
6. `grafana-health`: `/api/health` reports database ok and version `13.3.2`, through the API service
   proxy.
7. `grafana-login`: the generated password returns 200 from `/api/user`; anonymous `/api/search`
   returns 401; the Secret's `admin-password` is at least 32 characters and is not `admin`; the
   Grafana container takes `GF_SECURITY_ADMIN_PASSWORD` from `secretKeyRef`
   `grafana-admin`/`admin-password`. No request ever carries a wrong password (D6).
8. `datasource`: exactly one data source, uid `prometheus`;
   `/api/datasources/uid/prometheus/health` is OK.
9. `dashboards`: `osp-workload-pods` (folder Platform) and `9zNpieqik` (folder Delivery) are
   present.
10. `dashboard-queries`: every target of every dashboard Grafana's search lists is run as an
    instant query and must return `status: success`. Substitution by variable type:
    - `$__rate_interval`, `$__interval`, `$__range` and any variable of type `interval` become
      `5m`;
    - `$__interval_ms` and `$__range_ms` become `300000`; `$__range_s` becomes `300`;
    - every other `$var`, `${var}` or `${var:format}` becomes `.*`.

    Targets whose data source type is not `prometheus` are skipped (for example a Loki panel in
    another layer's dashboard). A `FAIL` line names the dashboard uid, the panel title and the
    namespace of the ConfigMap that ships it (found by uid among the labelled ConfigMaps), so a
    broken dashboard from another layer points at its owner.
11. `adapter`: the metrics adapter Deployment is available. Its readiness probe is `/healthz`, which
    checks Prometheus.
12. `objects-and-exposure`: the `allow-prometheus-api` and `grafana-ingress` NetworkPolicies and
    the `argo-rollouts` ServiceMonitor exist; Grafana's Service is a NodePort on the registry's
    port; no Service of the module release is NodePort or LoadBalancer; `monitoring` has no Ingress,
    no HTTPRoute and no Service of type LoadBalancer. Each kind is listed on its own, so a failed
    lookup (for example a missing HTTPRoute type) is reported, not read as "none found".
13. `promql-platform`: `promql.sh check platform`, through Grafana. If item 6 or item 7 failed, it
    runs through the API server instead and says so in a `NOTE promql-platform: …` line printed
    just before the item's line (the shared report helper prints no detail on a PASS line).
14. `guardrail-fit`: neither namespace has the `openchoreo.dev/environment` label, and every
    container of this layer's pods runs as an effective non-root user (`runAsNonRoot: true`, or a
    `runAsUser` above 0, at container or pod level).
15. `guardrail-audit`: no Gatekeeper audit violation names an object of this layer (the layer's
    pods, their owning Deployments, ReplicaSets, StatefulSets and Jobs, and the objects in the two
    Helm manifests). SKIP when the `constraints.gatekeeper.sh` API is missing.

**`test-observability`** (`scripts/observability/test-observability.sh`) changes the cluster and
always cleans up with a trap (namespace `obs-selftest` and the self-test ConfigMap in
`monitoring`). Its steps run in this order:

1. **Default password refused.** One `GET /api/user` with `admin:admin` returns 401. It is the only
   failed login of the run, and step 8 restarts Grafana afterwards.
2. **Provisioned dashboard is read-only.** `POST /api/dashboards/db` with the current model of
   `osp-workload-pods` and `overwrite: true` is refused with a 4xx status, and the stored version is
   unchanged.
3. **Dashboard loader.** A labelled ConfigMap with uid `obs-selftest` in `monitoring` is loaded
   within 90 s into folder `Selftest` and disappears within 90 s of deletion. Only then is the same
   ConfigMap applied in `obs-selftest`, and the dashboard must not appear during the next 90 s. The
   two copies share a uid, data key and folder, so they never exist at the same time: a copy in
   `monitoring` would hide a wrong load with its own 200, and deleting it would remove the shared
   file.
4. **Monitor selection and scrape access.** In `obs-selftest` (labelled
   `oss-platform.dev/team=obs-selftest`): a deny-all ingress NetworkPolicy, a `PROBE_IMAGE` pod
   labelled `openchoreo.dev/component: obs-selftest` serving `/metrics` on port `http` (9898), and a
   PodMonitor with no labels. Within 120 s `up{job="obs-selftest/obs-selftest"}` exists and is 0,
   which proves the unlabelled monitor was selected and the scrape is blocked.
   `promql.sh check platform` with a 20 s window then exits 1 with `FAIL  scrape-targets-down`. The
   scrape-access template is applied to `obs-selftest`; within 120 s the target's `up` is 1 and
   `promql.sh check platform` passes.
5. **Prometheus and Grafana refuse other namespaces.** Two one-shot pods in `obs-selftest`
   (`PROBE_IMAGE`, `curl -sS -m 5`), one against the Prometheus Service URL and one against
   Grafana's in-cluster `/api/health`, both end in phase Failed.
6. **Team visibility.** `promql.sh check teams team=obs-selftest` passes.
7. **Idempotency.** It records the UIDs and restart counts of this layer's long-running pods and
   the Secret's `resourceVersion`, runs `install-observability.sh` again and compares.
8. **Provisioning after restart.** It deletes the Grafana pod and waits up to 180 s for the same
   data source uid and dashboard uids, then logs in with the Secret's password.
9. **Target removed.** It deletes `obs-selftest` and waits up to 240 s until
   `count_over_time(up{job="obs-selftest/obs-selftest"}[30s])` returns no series: Prometheus has
   scraped no sample of the target for three of its intervals. A plain instant `up` query is not
   enough. The first live run showed that when the config reload that drops the job races the
   pod's removal, Prometheus writes no staleness marker, so the last sample answers for the
   5-minute lookback although the target and its job are gone. The trap still deletes the
   namespace as a safety net.

The idempotency step ignores every pod outside the layer selectors, so a restart elsewhere in the
namespace cannot make it flap.

### D12. Offline checks (`check-observability`, part of `just check`)

`scripts/observability/check-observability.sh` reports one line per check through `report.sh` and
runs them all even after a failure:

1. **Pins.** The D13 keys are present and well formed: 64 hex characters for each sha256,
   `sha256:` plus 64 hex characters for each digest. Exactly one promtool pin exists: any key that starts with `PROMTOOL_` or
   `PROMETHEUS_`, other than `PROMTOOL_VERSION` and `PROMTOOL_SHA256_*`, fails and is named.
2. **Charts.** Both chart archives are fetched with `helm pull` into `~/.cache/oss-platform/charts/`
   (outside the synced tree) when missing, and checked with `sha256sum -c`. This is the only step
   that uses the network, and it needs no credentials.
3. **Module render**, through the same `render_module` function the install uses
   (`scripts/observability/lib.sh`):
   - all five selector pairs are empty;
   - the rendered `Prometheus` runs `PROMTOOL_VERSION` (its `spec.version` without the leading `v`
     and any `-distroless` suffix), so promtool parses the rules as the running server does;
   - the Service `openchoreo-observability-prometheus` has port 9091 and targetPort 9090 (the
     consumer URL contract);
   - no Service is NodePort or LoadBalancer;
   - there is exactly one `prometheus-operator` Deployment and no Grafana object;
   - the kube-state-metrics allowlist, labels allowlist and collectors are a superset of
     `helm show values` from the archive;
   - every Deployment and Job container has memory requests and limits, as do `Prometheus` and
     `Alertmanager`, and the operator's config-reloader arguments carry a non-zero memory request
     and limit;
   - every Deployment and Job pod template matches a layer selector (D11): it carries
     `app.kubernetes.io/instance: observability-metrics-prometheus`, or it is the adapter's
     (`app: metrics-adapter-prometheus`).
4. **Grafana render**, through `render_grafana`:
   - a NodePort that matches the registry, and a `root_url` port that matches it;
   - no PVC, no init container and no test pod;
   - the Grafana image equals `docker.io/grafana/grafana:${GRAFANA_VERSION}-distroless@sha256:<hex>`
     and the loader image equals `quay.io/kiwigrid/k8s-sidecar:${GRAFANA_SIDECAR_VERSION}@sha256:<hex>`,
     as whole strings matching `@sha256:[0-9a-f]{64}$`, with the hex equal to the pin;
   - the Grafana and loader containers have memory requests and limits;
   - every container is non-root;
   - no Ingress, HTTPRoute or LoadBalancer Service;
   - exactly one data source, uid `prometheus`, with the contract URL;
   - the loader's `NAMESPACE` is `monitoring,falco-system`;
   - no rendered or repository role bound to `grafana` grants `secrets`.
5. **NetworkPolicies.** The Prometheus pod selectors equal the labels from the rendered
   `Prometheus` (`app.kubernetes.io/name: prometheus`, `operator.prometheus.io/name: <metadata.name>`).
   The sources and ports are as in D9, and the scrape-access policy is as in D9. `grafana-ingress`
   selects the label of the rendered Grafana pod, whose port `grafana` is 3000, and admits only the
   Prometheus pods and `0.0.0.0/0` except `10.42.0.0/16`, on TCP 3000; `k3d-config.yaml` sets no
   `--cluster-cidr`.
6. **Argo Rollouts ServiceMonitor** fields as in D8.
7. **Dashboards:**
   - valid JSON, with unique `uid` and `title`;
   - our dashboard has a `datasource` variable, no hard-coded datasource uid, and `$namespace` in
     every target;
   - the Argo file's sha256 equals `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256`;
   - `NOTICE` names `ARGO_ROLLOUTS_VERSION`;
   - `LICENSES/Apache-2.0.txt` exists.
8. **PromQL:**
   - `promql-checks.yaml` has a valid schema: unique names, the four sets, valid `expect`, and
     every `{{param}}` is defined.
   - `promtool check rules` passes on a generated rules file that holds every check query (params
     filled) and every dashboard expression (variables filled as in D11 item 10). This is a syntax
     check with the parser of the running Prometheus.
   - `promtool test rules` runs a test file generated from `tests/observability/promql/cases.yaml`.
     That file holds synthetic input series and expected values, keyed by check name or by
     dashboard panel title. The generator inserts the shipped expressions, so the test always checks
     what ships. Dashboard variables are filled the way Grafana does: `$environment` and `$team`
     with their values, and `$namespace` (All) with the alternation of the matching namespaces in
     the synthetic `kube_namespace_labels`. Cases:
     - a production namespace with 3 running and 1 pending pod gives `production-pods-running` 3,
       and a staging namespace is ignored;
     - 4 running production pods give at least 4;
     - with environment `production` and All namespaces, the Running pods panel equals
       `production-pods-running`, and every panel series that carries a `namespace` label belongs
       to a production namespace;
     - one Rollout with two ReplicaSets (stable and canary hashes) in a production namespace gives
       two series in the Pods by ReplicaSet panel;
     - `rollout_info{strategy="canary"}` in a production namespace gives `production-rollouts` 1 and
       `production-canary-rollouts` 1;
     - `rollout_info` scraped without `honorLabels` (namespace `argo-rollouts`) makes
       `rollout-info-own-namespace` return no data, and with the Rollout's namespace it returns 1;
     - no production namespace gives no data;
     - a namespace labelled `oss-platform.dev/team=payments` gives `team-namespaces` 1 for team
       `payments`, and the Namespaces panel with `$team=payments` gives 1;
     - one `up` series at 0 gives `scrape-targets-down` 1, and none gives 0.
9. **Single-stack guard.** Patterns live in `platform/observability/guard-patterns.txt`
   (`kube-prometheus-stack`, `prometheus-community/`, `prometheus-operator-crds`,
   `prometheus-operator/prometheus-operator`). Files with the extensions `.yaml`, `.yml`, `.json`,
   `.sh`, `.py`, `.toml`, `.just` and `justfile` must not match them, except under
   `platform/observability/`, `scripts/observability/` and `tests/observability/`. Prose
   (`docs/`, `openspec/`, `*.md`) and `versions.env` comments may name them. A hit fails and names
   the file.
10. **Argo Rollouts ownership guard.** Outside `platform/observability/` and
    `tests/observability/fixtures/`, any ServiceMonitor or PodMonitor whose selector names
    `argo-rollouts-metrics`, or any JSON file with `"uid": "9zNpieqik"`, fails and names the file.
11. **Tests.** Bootstrap's `check-tests` (`bats --recursive tests`) already runs
    `tests/observability/`; there the render tests skip with a message when the chart cache is
    cold. This item runs `bats tests/observability` again last, once item 2 has filled the cache,
    so the render tests always run in `just check`. The check fails if bats reports zero tests.
    `check-observability.bats` calls the script with `--no-bats`, which skips this item, so the
    tests never recurse.

Each script has its own bats file in `tests/observability/` (D17), with stubbed `helm`, `kubectl`
and `curl`. Notable cases:

- `promql.bats`: every runner outcome from the spec, set-level polling (a set of failing checks
  ends within its window plus one interval), a missing required parameter, parameter
  substitution, unsafe parameter rejection, and no credentials in recorded arguments.
- `install-observability.bats`: a checksum mismatch exits before any `helm upgrade`; the order of
  steps and waits; `image.sha` is passed without the `sha256:` prefix; the password is never in
  the output.
- `verify-observability.bats`: PASS, FAIL and SKIP; the fallback to the API server transport when
  Grafana's health or login fails; no recorded curl call carries a password other than the
  Secret's; a root pod outside the layer selectors is ignored; the lint substitutions and the
  skipped non-Prometheus target.
- `check-observability.bats`: fixture trees that each break one rule, for example a second stack,
  a NodePort drift, an edited Argo dashboard, a missing NOTICE, a prefixed image digest, a second
  Argo Rollouts ServiceMonitor, or a second promtool pin.

### D13. Pins (all in `versions.env`)

| Key | Value | Note |
|---|---|---|
| `OBSERVABILITY_METRICS_CHART` | `oci://ghcr.io/openchoreo/helm-charts/observability-metrics-prometheus` | OpenChoreo module |
| `OBSERVABILITY_METRICS_VERSION` | `0.8.0` | Pinned by OpenChoreo v1.3.3 |
| `OBSERVABILITY_METRICS_CHART_SHA256` | `916446da21fa16a3d3675bf8ca7ccda665e7ea5579f99d9ef9209fe133d56858` | Chart archive (= OCI layer digest) |
| `GRAFANA_CHART` | `oci://ghcr.io/grafana-community/helm-charts/grafana` | |
| `GRAFANA_CHART_VERSION` | `14.6.1` | |
| `GRAFANA_CHART_SHA256` | `1b6922e341b853d67a74f61515fd8b5234b6db4d0a19c910740a5ef677b38f62` | |
| `GRAFANA_VERSION` | `13.3.2` | Image tag `13.3.2-distroless` |
| `GRAFANA_IMAGE_DIGEST` | `sha256:d9425e704fa9dff189966b827fbc9b63befc5b443999c7b82193f1b1a73c74f7` | Multi-arch index; passed to the chart without `sha256:` |
| `GRAFANA_SIDECAR_VERSION` | `2.14.3` | `quay.io/kiwigrid/k8s-sidecar` |
| `GRAFANA_SIDECAR_IMAGE_DIGEST` | `sha256:52d311dcedd587421a236c4d6c621f05614c40a51386e955e0699dca97ec0880` | Multi-arch index; passed without `sha256:` |
| `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256` | `57566566bd049116f418dd60140d0fab4bd954904fb66959e7df030f7251175e` | `examples/dashboard.json` at `ARGO_ROLLOUTS_VERSION` (v1.10.2) |
| `PROMTOOL_VERSION` | `3.15.1` | Same parser as the running Prometheus. `TOOLS_CHECK`. |
| `PROMTOOL_SHA256_LINUX_AMD64` | `6a726885328ad9efebbf36e876ce2fb6225468a71fd1e7ce3ba666d5f4d97a84` | `prometheus-3.15.1.linux-amd64.tar.gz`; member `prometheus-3.15.1.linux-amd64/promtool` |

helm (v4.3.2, `add-openchoreo-core`) and yq (4.54.3, `bootstrap-repository`) are already pinned in
`TOOLS_CHECK`, so this change adds no row for them. promtool gets one row in bootstrap's
`install-tools.sh` table. It is the only promtool pin in the repository (D12 item 1);
`add-progressive-delivery` uses it.

The module's own images stay at the tags its chart pins: Prometheus, Alertmanager, the operator,
the config reloader, kube-state-metrics, the cert-gen job and the adapter. Overriding seven image
references would couple us to OpenChoreo's internal values layout. The verified chart archive fixes
those tags, which is why the spec pins chart archives by sha256 and only our own images by digest.

### D14. Footprint budget

| Container | Memory request | Memory limit | CPU request | Set by |
|---|---|---|---|---|
| prometheus | 512Mi | 2Gi | 200m | overlay |
| config-reloader (Prometheus) | 32Mi | 64Mi | 10m | overlay (spike 1.7: the operator's default is none) |
| alertmanager | 100Mi | 200Mi | 50m | module |
| config-reloader (Alertmanager) | 32Mi | 64Mi | 10m | overlay |
| prometheus-operator | 30Mi | 60Mi | 20m | module |
| kube-state-metrics | 64Mi | 256Mi | 20m | overlay |
| metrics-adapter | 64Mi | 128Mi | 20m | module |
| grafana | 256Mi | 1Gi | 100m | ours |
| grafana-sc-dashboard | 64Mi | 128Mi | 20m | ours |
| **Total (long-running)** | **about 1.13 GiB** | **about 3.9 GiB** | **450m** | of 27 GiB and 16 vCPU |

The cert-gen jobs ask for 32Mi and are limited to 64Mi, and exit after the install. Measured idle
working set on 2026-12-01 (task 9.8): prometheus 529 MiB, grafana 291 MiB, loader 77 MiB, operator
18 MiB (30 % of its limit, so it stays at 60Mi), kube-state-metrics 14 MiB, alertmanager 13 MiB,
each config-reloader 12 MiB, adapter 8 MiB; about 0.95 GiB in total. Disk use: a
10 GiB and a 1 GiB `local-path` volume, with retention capped at 8 GiB. The check
`stack-memory-gib` < 3 is the live guard.

### D15. Install sequence (`scripts/observability/install-observability.sh`)

The script uses `set -euo pipefail`, sources `scripts/lib/`, runs `load_versions` and calls
`require_cluster` first.

1. Fetch and verify both chart archives (D12 item 2). On a mismatch it exits before any cluster
   call and names the chart.
2. `ensure_namespace openchoreo-observability-plane` and `ensure_namespace monitoring`. The first
   normally exists already (`add-openchoreo-core`), and the helper never relabels an existing
   namespace.
3. `ensure_secret monitoring grafana-admin admin-user=admin admin-password=@random` (D6).
4. `helm upgrade --install observability-metrics-prometheus …` (D3), with `--timeout 10m` and
   without `--wait`, because Helm 4 changed what `--wait` covers. Then it waits in dependency order,
   each wait bounded:
   - `kubectl wait --for=condition=Established --timeout=5m` on every `monitoring.coreos.com` CRD;
   - `rollout status --timeout=5m` on the operator and kube-state-metrics Deployments;
   - poll up to 5 minutes until the operator reports `Reconciled` for the current generation of
     the `Prometheus` and `Alertmanager` resources (added during the build: an upgrade that changes
     their spec, or the operator's own arguments, reaches the StatefulSets only after Helm returns,
     and a rollout wait could otherwise see the old revision);
   - poll up to 5 minutes (150 × 2 s) for each operator StatefulSet to exist, naming the missing
     one on failure, then `rollout status --timeout=5m`;
   - poll up to 2 minutes for each PVC to be `Bound`;
   - `rollout status --timeout=5m` on the adapter last, because it exits until Prometheus answers.
5. `render-manifests.sh | kubectl apply --server-side --field-manager=oss-platform -f -`. This
   applies the ClusterRole `grafana-dashboard-reader`, the NetworkPolicy `allow-prometheus-api`,
   the ServiceMonitor and the two dashboard ConfigMaps. The scrape-access file is a template for
   other layers and is not applied here.
6. `helm upgrade --install grafana …` (D4, with `image.sha` and `sidecar.image.sha` as bare hex),
   then `rollout status deploy/grafana -n monitoring --timeout=5m`, then poll `/api/health` through
   the API service proxy for up to 120 s.
7. Print the next steps: `just open-grafana`, the URL and `just show-grafana-password`. Print no
   secret.

`uninstall-observability.sh` reverses steps 6, 5 and 4 and deletes `monitoring`. It leaves:

- the CRDs, because Helm never deletes `crds/`;
- the Prometheus and Alertmanager PVCs. The StatefulSets' PVC retention policy defaults to Retain,
  so the PVCs, and with them the `local-path` volumes, survive the StatefulSets. A reinstall
  reuses them.

`--purge-data` also deletes those PVCs. Because the StorageClass's reclaim policy is `Delete`, that
deletes the data. The script refuses to uninstall the module while OpenChoreo's
`ClusterObservabilityPlane` exists, unless `--force` is given. On this platform
`add-openchoreo-core` always creates it, so a normal uninstall needs `--force`. That is deliberate:
removing Prometheus empties the portal's metrics views, and the flag makes the operator say so.

### D16. Recipes and bring-up order

Recipes are in `[group('observability')]` in `just/observability.just`, imported by the root
`justfile` (or in the root file if the bootstrap layout has no imports). Server recipes use
bootstrap's delegation body. Each script is named after its recipe and lives in
`scripts/observability/`. Bootstrap's `on-server.sh` resolves `scripts/<recipe>.sh`, else the single
`scripts/*/<recipe>.sh`, so no top-level wrapper is needed; tests mirror them in
`tests/observability/`.

| Recipe | Group / where | Script | Does |
|---|---|---|---|
| `install-observability` | server | `install-observability.sh` | D15 |
| `uninstall-observability *flags` | server | `uninstall-observability.sh` | D15 |
| `verify-observability` | server | `verify-observability.sh` | D11, read-only |
| `test-observability` | server | `test-observability.sh` | D11, changes the cluster and cleans up |
| `verify-promql set *params` | server | `verify-promql.sh` | `promql.sh check`, parameters as `name=value` |
| `query-prometheus expr` | server | `query-prometheus.sh` | `promql.sh query`, with `[positional-arguments]` so the expression survives quoting |
| `show-grafana-password` | server | `show-grafana-password.sh` | `secret_value monitoring grafana-admin admin-password` |
| `open-grafana` | workstation | none (one line) | `just open-tunnels grafana` |
| `check-observability` | check, called by `just check` | `check-observability.sh` | D12 |
| `update-rollouts-dashboard` | docs (workstation, needs the network) | `update-rollouts-dashboard.sh` | Re-vendors the dashboard at `ARGO_ROLLOUTS_VERSION` and prints its sha256 |

**Bring-up order** (the order `add-policy-guardrails` and `add-runtime-security` already set):
foundation, OpenChoreo core, `install-gatekeeper`, `apply-policies`, `install-falco`,
`install-observability`, then `install-falco` again. As built, `add-runtime-security` has not
landed yet, so `scripts/openchoreo/create-platform.sh` runs `install-observability` straight after
`apply-policies`, with a comment where `add-runtime-security` inserts `install-falco` before it and
again after it. On the second run Falco's `auto` mode finds
the CRDs and switches forwarding on (ServiceMonitor, PrometheusRule, dashboard ConfigMap in
`falco-system`). Progressive delivery and the later layers follow. `just verify` and its layer registry belong to
`add-capstone-demo`, which registers `verify-observability`.

### D17. File layout

```
platform/observability/
  metrics-values.yaml                    D2
  grafana-values.yaml                    D4
  clusterrole-dashboard-reader.yaml      D4/D7
  networkpolicy-prometheus-api.yaml      D9
  scrape-access-networkpolicy.yaml       D9 (template for other layers; not applied here)
  servicemonitor-argo-rollouts.yaml      D8
  dashboards/workload-pods.json          D7 (ours)
  dashboards/argo-rollouts.json          D7 (vendored, Apache-2.0)
  promql-checks.yaml                     D10
  guard-patterns.txt                     D12 item 9
scripts/observability/
  lib.sh  promql.sh  render-manifests.sh                       shared
  install-observability.sh  uninstall-observability.sh  verify-observability.sh
  test-observability.sh  verify-promql.sh  query-prometheus.sh  show-grafana-password.sh
  check-observability.sh  update-rollouts-dashboard.sh         one per recipe
tests/observability/
  <script>.bats                          one per script above, including lib, promql and render-manifests
  promql/cases.yaml                      synthetic series and expectations for promtool (D12 item 8)
  fixtures/                              API responses and broken trees for bats
docs/observability.md
docs/adr/NNN-reuse-openchoreo-metrics-module.md
NOTICE, LICENSES/Apache-2.0.txt
```

Namespaces are created by `ensure_namespace`, so there is no namespace manifest. Every object this
layer applies outside Helm carries `app.kubernetes.io/managed-by: oss-platform`, the same label
the helper puts on namespaces.

## Risks / Trade-offs

- **[kube-router may not accept API-server-proxy, kubelet or admission-webhook traffic to pods it
  isolates]** → Spike 1.4 tests all three with both policies in place, including creating and
  deleting a throwaway PrometheusRule. Fallbacks: an `ipBlock` for the node's InternalIP (read at
  install time) in `allow-prometheus-api`; for the webhook, an additive policy
  `allow-operator-webhook` on the operator pod, port 10250, from the same `ipBlock`. The Grafana
  transport serves every check if the API server proxy stays blocked.
- **[Grafana locks the `admin` user after five failed logins]** → No read-only recipe sends a wrong
  password (D6, D11 item 7). `test-observability` sends one, then restarts Grafana. Spike 1.5
  confirms the lockout and that a restart clears it. If a person locks the account, the remedy is
  to wait five minutes or delete the Grafana pod; `docs/observability.md` says so. Meanwhile
  `verify-observability` reports the login failure and runs the PromQL checks through the API
  server.
- **[OpenChoreo component pods may lack `openchoreo.dev/environment`, or production Rollouts may
  render in an unexpected namespace]** → The checks and dashboard use namespace labels, which the
  guardrails already depend on. Spike 1.6 confirms the labels on a development component.
  Production is proved by `add-progressive-delivery`'s drill.
- **[A PodMonitor finds no target when the pod declares no container port]** → Spike 1.6 found that
  OpenChoreo's default component types render containers without `ports`, so a PodMonitor with
  `port` or `portNumber` drops the target. `docs/observability.md` says to use a ServiceMonitor on
  the component's Service for those; `add-progressive-delivery`'s type names its container port
  `http`, which its PodMonitor needs. The spike then proved D9 against OpenChoreo's real component
  policy: a ServiceMonitor target of the sample component reported `up` 0, and 9 s after
  `allow-prometheus-scrape` was applied in its namespace, `up` 1.
- **[`add-progressive-delivery` does not render the scrape-access policy]** → Its canary metrics
  would be missing. `scrape-targets-down` fails `verify-observability` while its PodMonitor's
  targets are down, so the gap is visible on the first drill.
- **[An upstream-script install of the module with its own values reverts our overlay]** → D3 and
  the ADR. `verify-observability` item 13 fails visibly, because the `container-ready` and
  `namespace-labels` checks need our overlay.
- **[A module bump (0.9.x) changes names, the service port or the CRD version]** →
  `check-observability` asserts the consumer contract (Service name and port, Prometheus pod labels,
  selectors, pod template labels) on every render, so a bump fails offline first.
- **[The operator's 60Mi limit (upstream) is too small as objects grow]** → Spike 1.7 records its
  working set after the full platform is up. If it goes above 70% of the limit, raise it in the
  overlay.
- **[The loader can read ConfigMaps cluster-wide]** → No Secrets. Accepted, see D7.
- **[Prometheus has `enableRemoteWriteReceiver: true` (module default), so `monitoring` and
  `argo-rollouts` pods could write samples]** → Low risk in a single-tenant lab, and Prometheus is
  not published (D5). Recorded in the docs. We do not override it, to stay on upstream's tested
  configuration.
- **[`scrape-targets-down` reports another layer's broken target]** → Intended: a target that
  cannot be scraped is a platform fault. The `FAIL` line's hint shows how to list the targets.
- **[`plugins.preinstall_disabled` may be the wrong key in Grafana 13.3]** → The key exists in
  13.3.2. Spike 1.5 also checks the start-up logs for plugin downloads.
- **[Docker Hub pull limits for the Grafana image]** → One pull per node, pinned by digest. The
  foundation already documents the limit.
- **[No persistence means user-made dashboards vanish on restart]** → This is intended (spec
  "Grafana state comes only from git"). `docs/observability.md` says so and shows how to add a
  dashboard as code.

## Migration Plan

- **Fresh cluster.** Bring-up runs `install-observability` after `install-falco`, then `install-falco`
  again (D16). Nothing to migrate.
- **Cluster where OpenChoreo's upstream script installed the module.** `install-observability` takes
  the release over (D3). Prometheus keeps its PVC and data. The operator re-renders the StatefulSet
  with the new selectors and resources, which is one Prometheus restart.
- **Rollback.** `helm rollback observability-metrics-prometheus <rev> -n openchoreo-observability-plane`
  and `helm rollback grafana <rev> -n monitoring`. The manifests are reverted by re-applying the
  previous commit's `render-manifests.sh`. The data volumes are not touched.
- **Removal.** `just uninstall-observability --force`. CRDs and PVCs stay unless `--purge-data` is
  given (D15).

## Open Questions

- Whether Grafana should later log in through ThunderID (OIDC). This depends on
  `add-openchoreo-core`'s client set-up. It does not change this design, because the admin login
  stays as a break-glass account.
