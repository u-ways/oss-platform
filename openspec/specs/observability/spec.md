# observability Specification

## Purpose

Gives the platform one metrics backend and a Grafana on top of it, with dashboards and
collection conventions kept as code and a PromQL check contract. Verification uses it to prove that
workloads, including production canaries managed by Argo Rollouts, are visible.

Some behaviour needs a production Rollout, which only `add-progressive-delivery` creates (the
guardrails admit nothing else in production). This capability proves those queries offline with
promtool over synthetic series. The live proof is handed off: `add-progressive-delivery`'s drill and
`add-capstone-demo`'s checks run `just verify-promql rollouts` and `just verify-promql production`
against the real Rollout.

## Requirements

### Requirement: Single metrics backend

The platform SHALL run exactly one Prometheus Operator and exactly one Prometheus server. Both
SHALL come from OpenChoreo's `observability-metrics-prometheus` module, installed as the Helm release
`observability-metrics-prometheus` in namespace `openchoreo-observability-plane`. That release SHALL
be the only source of the `monitoring.coreos.com` CRDs.

#### Scenario: One operator and one Prometheus in the cluster

- **WHEN** `just verify-observability` runs on a cluster where the observability layer is installed
- **THEN** exactly one Deployment in the cluster runs a `prometheus-operator` image, and exactly one `Prometheus` custom resource exists, named `openchoreo-observability` in `openchoreo-observability-plane`
- **AND** every `monitoring.coreos.com` CRD carries the annotation `operator.prometheus.io/version` equal to the running operator's image tag without its leading `v`

#### Scenario: A second stack is refused offline

- **WHEN** `just check` runs and a file with the extension `.yaml`, `.yml`, `.json`, `.sh`, `.py`, `.toml` or `.just`, or a `justfile`, outside `platform/observability/`, `scripts/observability/` and `tests/observability/` references the `kube-prometheus-stack` or `prometheus-operator` charts or the Prometheus Operator image
- **THEN** the check fails and names the file

### Requirement: Takeover of an upstream-script install

The install SHALL upgrade an existing `observability-metrics-prometheus` release in place with this
layer's values, for example one made by OpenChoreo's upstream k3d script. It SHALL never create a
second release of the same chart.

#### Scenario: Module already installed by OpenChoreo's upstream script

- **WHEN** the release `observability-metrics-prometheus` already exists in `openchoreo-observability-plane` with upstream default values, and `just install-observability` runs
- **THEN** the same release is upgraded to a new revision whose values include this layer's overlay
- **AND** `helm list --all-namespaces` shows exactly one release of the `observability-metrics-prometheus` chart

### Requirement: Monitors are selected without a release label

Prometheus SHALL select every ServiceMonitor, PodMonitor, Probe, ScrapeConfig and PrometheusRule in
every namespace, whatever its labels.

#### Scenario: Rendered selectors are empty

- **WHEN** `just check` renders the module release with this layer's values
- **THEN** the `Prometheus` resource has empty `serviceMonitorSelector`, `podMonitorSelector`, `probeSelector`, `scrapeConfigSelector` and `ruleSelector`, and empty namespace selectors for each

#### Scenario: An unlabelled PodMonitor in another namespace is selected

- **WHEN** `just test-observability` creates a PodMonitor with no labels in the throwaway namespace `obs-selftest`
- **THEN** within 120 seconds Prometheus reports a target with job `obs-selftest/obs-selftest`, and the target is gone after the namespace is deleted

### Requirement: Pod, container and namespace metrics

Prometheus SHALL hold container CPU and memory usage from the kubelet. From kube-state-metrics it
SHALL hold pod information with the owning ReplicaSet, pod phase, resource requests and limits,
container readiness, container restarts and namespace labels. The namespace labels SHALL include
the OpenChoreo key `openchoreo.dev/environment` and the platform's team key `oss-platform.dev/team`.

#### Scenario: Platform metric families are present

- **WHEN** `just verify-promql platform` runs
- **THEN** the checks for `kube_pod_info`, `kube_pod_status_phase`, `kube_pod_container_status_ready`, `kube_pod_container_status_restarts_total`, `kube_namespace_labels`, `container_cpu_usage_seconds_total` and `container_memory_working_set_bytes` each return at least one series and pass

#### Scenario: The module's own metrics are kept

- **WHEN** `just check` compares this layer's kube-state-metrics allowlist with the allowlist in the pinned module chart
- **THEN** every metric and label in the module's allowlist is also in this layer's allowlist, otherwise the check fails and names the missing entry

#### Scenario: Namespace labels are exported

- **WHEN** `just check` renders the module release with this layer's values
- **THEN** the kube-state-metrics namespace label allowlist contains `openchoreo.dev/environment` and `oss-platform.dev/team`

### Requirement: Prometheus endpoint for consumers

The platform SHALL serve the Prometheus HTTP API at
`http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091`.
It SHALL admit queries from pods in `openchoreo-observability-plane`, `monitoring` and
`argo-rollouts`, and from no other namespace.

#### Scenario: Grafana reaches Prometheus

- **WHEN** `just verify-observability` calls Grafana's health endpoint for the data source with uid `prometheus`
- **THEN** Grafana reports the data source as working

#### Scenario: The admission rule lists exactly the consumers

- **WHEN** `just check` inspects the NetworkPolicy that selects the Prometheus pods
- **THEN** its pod selector matches the labels of the pods that the Prometheus Operator creates for the rendered `Prometheus` resource, and its sources are exactly pods in the same namespace (any port) and pods in the namespaces `monitoring` and `argo-rollouts` (port 9090 only)

#### Scenario: Another namespace is refused

- **WHEN** `just test-observability` runs a pod in `obs-selftest` that requests the Prometheus URL with a 5-second timeout
- **THEN** the request fails and the pod ends in phase `Failed`

### Requirement: Prometheus and Alertmanager are not published

Prometheus and Alertmanager SHALL be reachable only inside the cluster and through the Kubernetes
API server. No Service of the module release SHALL be of type NodePort or LoadBalancer. The port
registry SHALL have no row for Prometheus or Alertmanager, so neither is published or tunnelled.

#### Scenario: Rendered module has no host-facing Service

- **WHEN** `just check` renders the module release with this layer's values
- **THEN** every Service in the render is of type ClusterIP

#### Scenario: No registry row for Prometheus or Alertmanager

- **WHEN** `just check` reads `platform/foundation/ports.tsv`
- **THEN** it fails and names the row if any row is named `prometheus` or `alertmanager`, or maps port 9090, 9091 or 9093

#### Scenario: Live Services stay internal

- **WHEN** `just verify-observability` runs
- **THEN** no Service of the module release in `openchoreo-observability-plane` is of type NodePort or LoadBalancer

### Requirement: Scrape access through restrictive network policies

The platform SHALL provide a reusable NetworkPolicy that admits ingress from the platform Prometheus
pods only. It SHALL select only OpenChoreo component pods (label `openchoreo.dev/component` present),
which OpenChoreo's own ingress policies already isolate. Applying it SHALL therefore never isolate a
pod that was open before. Verification SHALL fail while any scrape target is down.

#### Scenario: Allowance matches the real Prometheus pods

- **WHEN** `just check` evaluates the reusable scrape-access NetworkPolicy
- **THEN** its only source is pods labelled like the operator-created Prometheus pods in the namespace matched by `kubernetes.io/metadata.name: openchoreo-observability-plane`, it declares only ingress rules, and its pod selector requires the label `openchoreo.dev/component`

#### Scenario: A blocked target is reported, then admitted

- **WHEN** `just test-observability` puts a component-labelled pod behind a deny-all ingress policy with a PodMonitor for it
- **THEN** the target's `up` is 0 and the PromQL set `platform` fails with `FAIL` on `scrape-targets-down`
- **AND** after the scrape-access policy is applied to that namespace, within 120 seconds the target's `up` is 1 and the set `platform` passes

### Requirement: Grafana reachable only through the loopback tunnel

Grafana SHALL be exposed only as a NodePort. The NodePort SHALL be the one recorded for `grafana` in
the platform port registry, and the server SHALL publish it only on `127.0.0.1`. `just open-grafana`
on the workstation SHALL open it through ssh on the same workstation port. There SHALL be no Ingress,
HTTPRoute or LoadBalancer for Grafana.

#### Scenario: Open Grafana from the workstation

- **WHEN** `just open-grafana` runs on the workstation and `http://localhost:<grafana port>/api/health` is requested
- **THEN** the response reports database `ok` and version `13.3.2`

#### Scenario: Service and port registry agree

- **WHEN** `just check` runs
- **THEN** it fails if the Grafana Service type is not NodePort, or if its node port differs from the `grafana` entry in the port registry

#### Scenario: No other exposure

- **WHEN** `just check` renders the Grafana release, and `just verify-observability` inspects `monitoring`
- **THEN** neither finds an Ingress, an HTTPRoute or a Service of type LoadBalancer

### Requirement: Grafana refuses pods of other namespaces

Inside the cluster, only the platform Prometheus pods SHALL reach Grafana, for its scrape. Pods in
every other namespace SHALL be refused, so none can lock the admin user with failed logins or read
Grafana's metrics. The tunnel and the Kubernetes API server proxy SHALL keep reaching Grafana.

#### Scenario: Grafana's ingress rule lists exactly its sources

- **WHEN** `just check` inspects the NetworkPolicy that selects the Grafana pod
- **THEN** its pod selector matches the label of the rendered Grafana pod, and its sources are exactly the operator-created Prometheus pods in `openchoreo-observability-plane` and the addresses outside k3s's pod network (`0.0.0.0/0` except `10.42.0.0/16`, which `platform/foundation/k3d-config.yaml` does not change), on TCP 3000 only

#### Scenario: Another namespace cannot reach Grafana

- **WHEN** `just test-observability` runs a pod in `obs-selftest` that requests Grafana's in-cluster `/api/health` with a 5-second timeout
- **THEN** the request fails and the pod ends in phase `Failed`, while `just open-grafana` and the API server proxy still reach Grafana

### Requirement: Generated Grafana admin credentials

The install SHALL generate the Grafana admin password per cluster into the Secret
`monitoring/grafana-admin` through the platform's secret helper, and SHALL never overwrite an
existing value. The password SHALL never be written to git, logs or command arguments. Only
`just show-grafana-password` SHALL print it. Anonymous access and self sign-up SHALL be disabled.
Read-only verification SHALL never send a wrong password, so it cannot trigger Grafana's login
lockout.

#### Scenario: First install generates a password

- **WHEN** `just install-observability` runs and `monitoring/grafana-admin` does not exist
- **THEN** the Secret is created through the platform's secret helper, with key `admin-user` set to `admin` and key `admin-password` holding a generated value that meets the platform's secret rules (at least 32 characters)
- **AND** the install output does not contain the password

#### Scenario: Re-install keeps the password

- **WHEN** `just install-observability` runs again
- **THEN** the `admin-password` value is unchanged and logging in with it still returns HTTP 200 from `/api/user`

#### Scenario: Default password refused

- **WHEN** `just test-observability` requests `/api/user` once with `admin:admin`
- **THEN** Grafana answers HTTP 401

#### Scenario: Anonymous access refused

- **WHEN** `just verify-observability` requests `/api/search` without credentials
- **THEN** Grafana answers HTTP 401

#### Scenario: Default password ruled out without a login attempt

- **WHEN** `just verify-observability` runs
- **THEN** it checks that the Secret's `admin-password` is at least 32 characters and not `admin`, and that Grafana takes `GF_SECURITY_ADMIN_PASSWORD` from that Secret key
- **AND** none of its requests to Grafana carries a password other than the Secret's

### Requirement: Grafana state comes only from git

Grafana SHALL keep no persistent volume. Its data source, dashboards, folders and settings SHALL be
provisioned from this repository at every start. Provisioned dashboards SHALL NOT be editable or
savable from the UI or the API.

#### Scenario: Restart restores the same state

- **WHEN** the Grafana pod is deleted
- **THEN** within 180 seconds the new pod serves the same data source uid and the same dashboard uids, and the password in `monitoring/grafana-admin` still logs in

#### Scenario: Provisioned dashboard cannot be saved

- **WHEN** `just test-observability` posts the model of `osp-workload-pods` to `/api/dashboards/db` with `overwrite` set to true, using the admin credentials
- **THEN** Grafana refuses it with a 4xx status and the dashboard's stored version is unchanged

### Requirement: Prometheus data source

Grafana SHALL provision exactly one data source. It SHALL be named `Prometheus`, have uid
`prometheus`, point to the platform Prometheus endpoint, be the default and be read-only.

#### Scenario: Data source is provisioned

- **WHEN** `/api/datasources` is requested with the admin credentials
- **THEN** it lists exactly one data source with uid `prometheus`, type `prometheus`, `isDefault` true, `readOnly` true, and the platform Prometheus URL

### Requirement: Dashboards provisioned from labelled ConfigMaps

Grafana SHALL load a dashboard from every ConfigMap labelled `grafana_dashboard: "1"` in the platform
namespaces `monitoring` and `falco-system`, into the folder named by the annotation
`grafana_folder`. It SHALL ignore labelled ConfigMaps in any other namespace. The dashboard loader
SHALL be able to read ConfigMaps, and no Secrets. Other layers SHALL ship their dashboards through
this contract.

#### Scenario: A new dashboard ConfigMap is loaded

- **WHEN** a labelled ConfigMap with a dashboard of uid `obs-selftest` and annotation `grafana_folder: Selftest` is created in `monitoring`
- **THEN** within 90 seconds `/api/dashboards/uid/obs-selftest` returns HTTP 200 and the dashboard is in folder `Selftest`, and after the ConfigMap is deleted the dashboard disappears within 90 seconds

#### Scenario: ConfigMaps outside the platform namespaces are ignored

- **WHEN** the same labelled ConfigMap is created in a throwaway namespace instead, while no copy exists in `monitoring`
- **THEN** `/api/dashboards/uid/obs-selftest` returns HTTP 404 throughout the next 90 seconds

#### Scenario: Loader cannot read Secrets

- **WHEN** `just check` renders the Grafana release and this layer's RBAC objects
- **THEN** no role bound to Grafana's service account grants any verb on `secrets`

### Requirement: Workload pods dashboard

Grafana SHALL provide the dashboard "Platform / Workload pods" (uid `osp-workload-pods`). Its
variables SHALL choose an OpenChoreo environment, optionally a team, and then the namespaces that
match. Its panels SHALL show, for the selected namespaces: the number of namespaces, running pods,
pods by phase, pods by owning ReplicaSet, CPU and memory by pod, container restarts and containers
that are not ready.

#### Scenario: Production pods are shown

- **WHEN** `just check` evaluates the dashboard's expressions with promtool over synthetic series, with environment `production` and all namespaces selected
- **THEN** every series they return that carries a `namespace` label belongs to a namespace labelled `openchoreo.dev/environment=production`, and the Running pods panel returns the same value as the PromQL check `production-pods-running`

#### Scenario: Canary and stable are told apart

- **WHEN** `just check` evaluates the Pods by ReplicaSet expression with promtool over synthetic series of one production Rollout with a stable and a canary ReplicaSet
- **THEN** it returns two series, one per ReplicaSet

#### Scenario: Namespaces of one team are counted

- **WHEN** `just check` evaluates the Namespaces panel with promtool, with the team variable set to `payments` and one namespace labelled `oss-platform.dev/team=payments`
- **THEN** the panel returns 1

#### Scenario: Every panel query is valid

- **WHEN** `just verify-observability` runs every Prometheus target of every provisioned dashboard, with interval variables replaced by durations and other variables by match-all values
- **THEN** Prometheus answers each with status `success`; a target whose data source is not Prometheus is skipped; and an expression that fails to parse fails the check, naming the dashboard, the panel and the namespace of the ConfigMap that ships it

### Requirement: Official Argo Rollouts dashboard

Grafana SHALL provide the Argo Rollouts project's example dashboard (uid `9zNpieqik`). The file SHALL
be byte for byte the one published at the pinned Argo Rollouts version. Its sha256 SHALL be recorded
in the versions file, and its Apache-2.0 origin SHALL be attributed in `NOTICE`. This layer SHALL be
its only provider.

#### Scenario: Vendored file is unmodified and attributed

- **WHEN** `just check` runs
- **THEN** it fails if the vendored dashboard's sha256 differs from `ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256`, or if `NOTICE` lacks the Argo Rollouts attribution with the pinned version

#### Scenario: Dashboard is available

- **WHEN** Grafana's search API is queried for uid `9zNpieqik`
- **THEN** it returns the dashboard titled "Argo Rollouts"

#### Scenario: A second copy is refused

- **WHEN** `just check` runs and a JSON file outside `platform/observability/` and `tests/observability/fixtures/` contains `"uid": "9zNpieqik"`
- **THEN** the check fails and names the file

### Requirement: Argo Rollouts controller metrics

Prometheus SHALL scrape the Argo Rollouts controller's `argo-rollouts-metrics` Service in namespace
`argo-rollouts`, on its `metrics` port, with job label `argo-rollouts-metrics`, through exactly one
monitor owned by this layer. It SHALL keep the metrics' own `namespace` label, so that Rollout series
carry the namespace of the Rollout and not that of the controller.

#### Scenario: Controller not installed yet

- **WHEN** `just install-observability` runs and namespace `argo-rollouts` does not exist
- **THEN** the install succeeds and the Argo Rollouts ServiceMonitor exists in `monitoring`

#### Scenario: Monitor keeps the Rollout's namespace

- **WHEN** `just check` inspects the Argo Rollouts ServiceMonitor and evaluates the `rollouts` set with promtool over synthetic series
- **THEN** the monitor selects `app.kubernetes.io/name: argo-rollouts-metrics` in `argo-rollouts` on port `metrics` with `honorLabels: true`; `rollout-info-own-namespace` returns 1 for a `rollout_info` series in the Rollout's namespace and no data for one relabelled to `argo-rollouts`

#### Scenario: Only one monitor scrapes the controller

- **WHEN** `just check` runs and a ServiceMonitor or PodMonitor outside `platform/observability/` and `tests/observability/fixtures/` selects `argo-rollouts-metrics`
- **THEN** the check fails and names the file

### Requirement: PromQL check contract

The repository SHALL keep named PromQL checks in one versioned file, grouped in sets.
`just verify-promql <set>` SHALL poll the checks of the set until each passes or its window ends,
and compare the single returned value with the check's expectation. It SHALL print one PASS or FAIL
line per check, and exit 0 only when every check passes. A whole set SHALL finish within its longest
window plus one polling interval.

#### Scenario: All checks pass

- **WHEN** `just verify-promql platform` runs on a healthy cluster
- **THEN** it prints one `PASS` line per check, with the check name and observed value, and exits 0

#### Scenario: Value outside the expectation

- **WHEN** a check's query returns a value that does not meet its expectation until its window ends
- **THEN** the runner prints `FAIL` with the check name, the observed value and the expectation, and exits 1

#### Scenario: Query returns no data or several series

- **WHEN** a check's query returns an empty result, or more than one series, until its window ends
- **THEN** the runner prints `FAIL` with `no data` or `ambiguous result` for that check and exits 1

#### Scenario: A failing set is bounded

- **WHEN** every check of a set keeps failing
- **THEN** the runner reports all of them and exits 1 within the set's longest window plus one polling interval

#### Scenario: Unknown set

- **WHEN** `just verify-promql` is called with a set name that the checks file does not define
- **THEN** it lists the defined sets and exits 2 without querying Prometheus

#### Scenario: Missing required parameter

- **WHEN** `just verify-promql teams` runs without a `team=<name>` argument
- **THEN** it names the missing parameter `team` and exits 2 without querying Prometheus

### Requirement: PromQL transports

The runner SHALL send queries through Grafana's data source proxy by default, which proves the
Grafana data source. On request, it SHALL send them through the Kubernetes API server's service proxy
straight to Prometheus. Neither transport SHALL start a port-forward or leave a process behind, and
neither SHALL put credentials in a command's arguments.

#### Scenario: Through Grafana

- **WHEN** `just verify-promql platform` runs with the default transport
- **THEN** every query is sent to Grafana's `/api/datasources/proxy/uid/prometheus/api/v1/query` with the generated admin credentials, passed on standard input

#### Scenario: Through the API server

- **WHEN** the runner is called with the API server transport
- **THEN** every query is sent through the Kubernetes API service proxy to the Prometheus service, and the checks give the same PASS or FAIL results as through Grafana

### Requirement: One-off queries

`just query-prometheus '<expr>'` SHALL run one instant query and print one line per series, with the
series labels and the value. It SHALL exit non-zero when Prometheus reports an error.

#### Scenario: Query pods by namespace

- **WHEN** `just query-prometheus 'count by (namespace) (kube_pod_info)'` runs
- **THEN** it prints one line per namespace with its pod count and exits 0

#### Scenario: Invalid expression

- **WHEN** `just query-prometheus 'sum(('` runs
- **THEN** it prints Prometheus's parse error and exits 1

### Requirement: Production visibility checks

The PromQL set `production` SHALL count running pods and Rollouts in namespaces labelled
`openchoreo.dev/environment=production`, through the namespace-label metric. It SHALL not depend on
namespace names.

#### Scenario: Production canary is visible

- **WHEN** `just check` evaluates the `production` set with promtool over synthetic series of a production namespace with 4 running pods and a `rollout_info` series with `strategy="canary"`, plus a staging namespace with running pods
- **THEN** `production-pods-running` returns 4, `production-rollouts` returns 1 and `production-canary-rollouts` returns 1, and the staging pods are not counted

#### Scenario: No production namespace

- **WHEN** `just check` evaluates the `production` set with promtool over synthetic series that have no production namespace
- **THEN** every check of the set returns no data, so the runner would report `FAIL`

### Requirement: Team visibility check

The PromQL set `teams` SHALL count the namespaces that carry the label `oss-platform.dev/team` with
the value given as the `team` parameter, so that onboarding a team can be checked in Prometheus.

#### Scenario: A newly labelled namespace is counted

- **WHEN** `just test-observability` labels the namespace `obs-selftest` with `oss-platform.dev/team=obs-selftest` and runs the `teams` set with `team=obs-selftest`
- **THEN** within 120 seconds `team-namespaces` returns at least 1 and the set passes

### Requirement: Layer verification

`just verify-observability` SHALL check the layer read-only and print one PASS, FAIL or SKIP line per
item through the platform's shared report helper, and exit non-zero if any item fails. SKIP is
allowed only when a layer that an item depends on is not installed. The items are listed in the
design (D11).

#### Scenario: Healthy layer

- **WHEN** `just verify-observability` runs after `just install-observability`
- **THEN** every item prints `PASS`, or `SKIP` for the Gatekeeper audit when Gatekeeper is absent, and the command exits 0

#### Scenario: Grafana down

- **WHEN** the Grafana Deployment is scaled to zero and `just verify-observability` runs
- **THEN** the Grafana items print `FAIL`; the PromQL item runs through the API server transport, where `grafana-scraped` fails and every other `platform` check passes; and the command exits 1

### Requirement: Install order and readiness

`just install-observability` SHALL return success only after these are true: the
`monitoring.coreos.com` CRDs are established; the operator-created Prometheus and Alertmanager
StatefulSets have rolled out with bound volumes; the metrics adapter is available; Grafana reports
healthy. It SHALL apply monitors only after their CRDs are established.

#### Scenario: Helm returns before Prometheus exists

- **WHEN** the module's Helm install finishes before the operator has created the Prometheus StatefulSet
- **THEN** the install waits until `statefulset/prometheus-openchoreo-observability` and `statefulset/alertmanager-openchoreo-observability` have rolled out, or fails after 5 minutes and names the missing StatefulSet

### Requirement: Idempotent install

Running `just install-observability` again on an installed layer SHALL change no long-running
workload of this layer. It SHALL leave the Grafana admin Secret unchanged. Pods of other layers in
the same namespaces SHALL not affect the result.

#### Scenario: Second run

- **WHEN** `just install-observability` runs twice in a row
- **THEN** after the second run no long-running pod of this layer (selected by its release and operator labels) has restarted or been replaced, and the Secret's `resourceVersion` is unchanged

#### Scenario: Other layers' pods are ignored

- **WHEN** a pod without this layer's labels restarts in `openchoreo-observability-plane` while the idempotency test runs
- **THEN** the test result does not change

### Requirement: Pinned and verified versions

Every chart archive of this layer SHALL be pinned by version and sha256 in the single versions file
and verified before any release changes. The Grafana and dashboard-loader images SHALL be pinned by
digest, and the vendored Argo Rollouts dashboard by sha256. The module's own images SHALL be those
fixed by its verified chart archive. promtool SHALL be pinned exactly once, at the version of the
running Prometheus.

#### Scenario: Tampered chart archive

- **WHEN** a downloaded chart archive's sha256 differs from the versions file
- **THEN** `just install-observability` exits non-zero before any Helm release changes and names the chart

#### Scenario: Image references match the pins exactly

- **WHEN** `just check` renders the Grafana release
- **THEN** the Grafana and loader image references each end in `@sha256:` followed by exactly 64 hex characters equal to the pinned digest, and a fixture that passes the digest with its `sha256:` prefix fails the check

#### Scenario: One promtool pin

- **WHEN** `just check` reads the versions file and finds a second promtool or Prometheus release pin
- **THEN** the check fails and names the key

### Requirement: Footprint budget

Every container of the module release and of Grafana SHALL declare a memory request and a memory
limit. This includes the jobs, the Grafana dashboard loader and the containers that the Prometheus
Operator creates. The combined working set of these pods SHALL stay below 3 GiB.

#### Scenario: Limits declared in the rendered releases

- **WHEN** `just check` renders both releases with this layer's values
- **THEN** it fails if any container of a Deployment or Job, including Grafana and its loader, or the `Prometheus` or `Alertmanager` resource, lacks a memory request or limit

#### Scenario: Limits present on running pods

- **WHEN** `just verify-observability` inspects the running pods of this layer, including the operator-created Prometheus and Alertmanager pods
- **THEN** every container has a memory request and a memory limit

#### Scenario: Working set within budget

- **WHEN** `just verify-observability` runs on an idle cluster
- **THEN** the PromQL check `stack-memory-gib` returns less than 3

### Requirement: Compatible with the admission guardrails

The namespaces `monitoring` and `openchoreo-observability-plane` SHALL carry no
`openchoreo.dev/environment` label. Every container of this layer's pods SHALL run as a non-root
user. No Gatekeeper constraint SHALL deny or report an object of this layer. Pods of other layers
in the same namespaces are outside this requirement.

#### Scenario: No guardrail violations

- **WHEN** `just verify-observability` reads the audit results of every Gatekeeper constraint
- **THEN** no violation names an object of this layer, and every container of this layer's pods has `runAsNonRoot: true` or a `runAsUser` above 0 in its container or pod security context

#### Scenario: Another layer's root pod is ignored

- **WHEN** a pod without this layer's labels runs as root in `openchoreo-observability-plane`
- **THEN** the guardrail item of `just verify-observability` still passes
