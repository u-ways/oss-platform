# Design

## Context

See proposal.md for the motivation. This change lands after bootstrap-repository,
add-platform-foundation, add-openchoreo-core, add-policy-guardrails and add-observability. Their
designs are already written, so the interfaces below are taken from them by name and owner, not
assumed. Task 1.1 re-reads the merged files and stops the change if any of them moved.

### What OpenChoreo v1.3.3 allows (verified in the public source at tag `v1.3.3`)

| # | Fact | Where |
|---|---|---|
| F1 | `workloadType` is one of `deployment`, `statefulset`, `cronjob`, `job`, `proxy`. There is no Rollout workload type. | `api/v1alpha1/componenttype_types.go` |
| F2 | The admission webhook requires exactly one resource template whose kind equals the workload type (one `Deployment` for `deployment`) and rejects other built-in workload kinds. Any other kind, including `argoproj.io/v1alpha1` `Rollout`, is allowed as an extra resource. Kinds must be literals. | `internal/validation/component/resource_template.go` (`ValidateWorkloadResources`) |
| F3 | Trait `removes` may not delete workload kinds, so a trait cannot replace the Deployment. | `api/v1alpha1/trait_types.go` |
| F4 | ReleaseBinding readiness for a `deployment` type keys on the primary Deployment. If it is missing the binding stays at "Primary workload not found" for ever; if it has `replicas: 0` its health is `Suspended`, which counts as Ready. | `internal/controller/releasebinding/controller_status.go`, `internal/controller/renderedrelease/controller_status.go` |
| F5 | Kinds without a built-in health check (Rollout, AnalysisTemplate) are reported Healthy once they exist. | `renderedrelease/controller_status.go` (`getUnknownResourceHealth`) |
| F6 | Rendered resources are applied with server-side apply, `ForceOwnership` and the controller's field manager on every reconcile. Fields we do not render (`spec.paused`, `status`, controller annotations) stay with their own managers. A replicas-0 Deployment only shortens the requeue interval. | `renderedrelease/controller.go` |
| F7 | The `dp-resource-hash` and `restartedAt` pod-template annotations are added only to kind `Deployment`. | `internal/pipeline/component/pipeline.go`, `renderedrelease/controller.go` |
| F8 | The ConfigMap that carries plain environment variables has a fixed name per component and environment (not content-addressed), so every ReplicaSet of a component reads the same, mutable ConfigMap. | `internal/pipeline/component/context/derived.go` |
| F9 | The data-plane cluster agent (ServiceAccount `cluster-agent-dataplane`) proxies every apply with its own RBAC. Its stock ClusterRole has no `argoproj.io` or `monitoring.coreos.com` rules, and already grants `*` on `networking.k8s.io` `networkpolicies`. | `install/helm/openchoreo-data-plane/templates/cluster-agent/clusterrole.yaml` |
| F10 | The CEL context exposes `metadata.environmentName`, `metadata.namespace`, `metadata.labels`, `metadata.podSelectors`, `workload.container.image`, `workload.endpoints`, `configurations.configs.envs`, and the `ext.Strings`, optional-types, lists and two-variable comprehension libraries plus `oc_omit()`. It exposes no Workload metadata (so no Workload annotations) and not `Environment.spec.isProduction`. | `internal/pipeline/component/context/types.go`, `internal/template/custom_functions.go` |
| F11 | Data-plane namespaces and rendered objects carry `openchoreo.dev/namespace`, `openchoreo.dev/project`, `openchoreo.dev/component` and `openchoreo.dev/environment` labels. | `internal/labels/labels.go`, `releasebinding/controller.go` |
| F12 | With `autoDeploy`, a Workload change creates ComponentRelease `<component>-<hash>` (deterministic hash) and binds it to the root environment as `<component>-<env>`. A ComponentRelease is an immutable snapshot of type, traits, profile and workload, and users may create one. The ReleaseBinding webhook does not enforce promotion order. | `internal/controller/component/controller.go`, `internal/webhook/componentrelease`, `internal/webhook/releasebinding` |
| F13 | Every component pod gets an Ingress NetworkPolicy `openchoreo-<component>` that admits only same-namespace pods on the endpoint ports, namespace-visibility peers, and pods labelled as system components for internal or external endpoints. It opens each endpoint's `port`, not its `targetPort`. Prometheus in another namespace is not admitted. | `internal/networkpolicy/networkpolicy.go` (`MakeComponentPolicies`) |
| F14 | In the CEL context `workload.endpoints.<name>.targetPort` defaults to `port`; the Service maps `port` to `targetPort` (`workload.toServicePorts()`). | `context/component.go`, `context/derived.go` (`buildServicePorts`) |
| F15 | `ReleaseBinding.spec.workloadOverrides.container.env` is merged into the Workload by key before rendering, so an override changes the rendered env like a Workload edit would. | `context/workload.go` (`MergeWorkloadOverrides`), `api/v1alpha1/releasebinding_types.go` |
| F16 | A project's cell namespace `dp-<ns>-<project>-<env>-<hash8>` is rendered only by a ProjectReleaseBinding for that environment, and a Project applied with kubectl must set `spec.type`. | `controller/projectreleasebinding/controller_render.go`; add-openchoreo-core and add-team-tenancy contracts; upstream `samples/getting-started/project.yaml` |

### What Argo Rollouts v1.10.2 gives us (verified against the release)

- Release assets with published digests: `install.yaml` (CRDs, controller, metrics Service
  `argo-rollouts-metrics` port `metrics` 8090, no namespace set), `dashboard-install.yaml`
  (Deployment, ClusterRole, ClusterRoleBinding and ClusterIP Service `argo-rollouts-dashboard`
  on 3100) and `kubectl-argo-rollouts-linux-amd64`.
- Both images run as `USER 999`. The controller manifest sets `runAsNonRoot` but no
  `runAsUser`, which our root-prevention policy treats as UID -1. The dashboard manifest has no
  security context at all.
- The dashboard's ClusterRole grants `update` and `patch` on `rollouts`, `rollouts/status` and
  `apps/deployments` cluster-wide, and its API serves unauthenticated `PUT
  /rollouts/api/v1/rollouts/{ns}/{name}/promote|abort|restart|retry|undo` and set-image calls.
- `workloadRef` (`docs/migrating.md`): the Rollout takes its pod template from a Deployment.
  Updating the Deployment's template starts a canary, `scaleDown: never` leaves the Deployment's
  replicas alone, and the controller writes a `rollout.argoproj.io/workload-generation`
  annotation on the Rollout.
- `kubectl argo rollouts promote` and `abort` patch the `status` subresource (`promote` also
  sets `spec.paused: false`, but only when `spec.paused` is true), so they do not fight
  OpenChoreo's apply.
- Release binaries print `kubectl-argo-rollouts: v1.10.2` only when built from a clean tagged
  tree, otherwise `v1.10.2+<sha7>` (`utils/version/version.go`), so checks match both.
- It is built against `k8s.io/client-go` v0.34.5, while the foundation runs k3s v1.36.6. That is
  outside client-go's documented skew and untested upstream; spike S1 covers it.
- From the earlier capstone run on the same server: plain `kubectl apply` of `install.yaml`
  fails with `metadata.annotations: Too long`, and server-side apply works. With 4 replicas and
  no traffic router, the split at 25% measured 9 of 40 requests. Without `honorLabels` the
  controller metrics lose the Rollout's namespace. Setting the template back to the stable
  version after an abort returns the Rollout to Healthy.

### Interfaces taken from earlier changes

| Interface | Value (owner) | How this change uses it |
|---|---|---|
| Versions file | `versions.env`, `KEY=value`; each tool has `<TOOL>_VERSION` (or `<TOOL>_VERSION_KEY`) and `<TOOL>_SHA256_LINUX_AMD64`; tools join `TOOLS_CHECK` or `TOOLS_SERVER` and get one row in the `install-tools.sh` table (bootstrap-repository D5, D6, D16) | New keys only, listed under "Versions"; reused keys name their owner |
| Recipes | `[verb]-[noun]`; a server recipe is `[group('server')]` + `[positional-arguments]` with the body `@scripts/on-server.sh {{ recipe_name() }} "$@"` and an executable `scripts/<recipe>.sh` with a test; `check-justfile` enforces it; area recipes live in `just/<area>.just` (bootstrap-repository D2, D3, D16, D17; add-observability) | D13 |
| Sync | `on-server.sh` runs `sync-server.sh` (`rsync -az --delete-after --filter=':- .gitignore'`), so gitignored server paths survive a sync (bootstrap-repository D4) | `.evidence/` needs no extra filter |
| Shell library | `scripts/lib/{common,kube,report}.sh`: `KUBECONFIG=${XDG_STATE_HOME:-~/.local/state}/oss-platform/kubeconfig` exported, context `k3d-oss-platform`, `require_cluster`, `check`/`warn_check`/`skip_check`/`report_exit` and the `VERIFY_ROWS` rows (bootstrap's `report.sh` as extended by add-platform-foundation D5, D11, C6) | Every server script; Python only runs under these wrappers (D13) |
| Ports | registry row `rollouts`: server `127.0.0.1:3100` → NodePort 30031, workstation 3100, default tunnel, URL `http://localhost:3100/rollouts`; `just open-tunnels <names>` (add-platform-foundation D9, ports.tsv, C3) | Dashboard Service `nodePort: 30031`; `open-rollouts` = `just open-tunnels rollouts` |
| Images | Applications are built in GitHub CI and pulled anonymously from GHCR; nothing is built on the server (add-platform-foundation D6) | The probe is published by CI (D9) |
| Server tools | `ARGO_ROLLOUTS_VERSION=1.10.2` and `KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64`, plugin in `TOOLS_SERVER`; gator from `GATEKEEPER_VERSION` (add-platform-foundation D7) | Controller version and plugin come from the same key; no second install |
| OpenChoreo | Namespace `default`, pipeline `default` (`development` → `staging` → `production`), ClusterProjectType `default`, data-plane namespace `openchoreo-data-plane`, ServiceAccount `cluster-agent-dataplane`; one ProjectReleaseBinding per environment per Project (add-openchoreo-core D10, D12) | D11 binding, drill project (D12) |
| Guardrails | Constraint `production-requires-argo-rollouts`; workload constraints select `openchoreo.dev/environment` in staging/production; the Gatekeeper `Config` excludes `argo-rollouts` from every process; workload contract: `commit-sha` is a full 40-character SHA; scan and coverage data are reviewed files; `just verify-policies --require-rollouts` is this change's job once the CRD exists (add-policy-guardrails D3, D7, D9, D11, migration step 2) | D10, D12 step 0, task 3.6 |
| Observability | Prometheus Service `openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091` (container port 9090); every monitor selector empty, so no selector label; `allow-prometheus-api` admits `argo-rollouts` on 9090; ServiceMonitor `monitoring/argo-rollouts` (honorLabels) and Grafana dashboard uid `9zNpieqik` are owned there and must not be copied; canonical `platform/observability/scrape-access-networkpolicy.yaml`; `just verify-promql <set>`, `just query-prometheus`, `scripts/observability/promql.sh query --via apiserver`; promtool `PROMTOOL_VERSION=3.15.1` (add-observability D2, D8, D9, D10, D13, D16) | D4, D5, D12, D14 |
| Team tenancy (later change, nothing here depends on it) | Team cells (`team-project`) will admit `openchoreo-observability-plane`; projects with ClusterProjectType `default` do not (add-team-tenancy D7) | Why D5 renders its own scrape policy in every namespace |
| Capstone | `verify-<layer>` is a `rows` layer with stable check ids printed through `report.sh` (JSON rows when `VERIFY_ROWS` is set, add-platform-foundation D11); throwaway objects labelled `oss-platform.dev/verify=<layer>`; evidence under `.evidence/<capability>/`; `drill-capstone` reuses `drill-canary` if it accepts a component (add-capstone-demo D1, D2, D10) | Spec "Read-only verification", D12 |
| CLI | `osp` registers apps with image tag = 40-hex commit SHA and `OSP_COMPONENT_TYPE` (add-osp-cli D6) | `deployment/rollout-service` is the golden-path type osp-cli adopts |

## Goals / Non-Goals

**Goals:**

- One component type that a team picks once and that does the right thing in each
  environment: rolling Deployments before production, a policy-compliant canary in production.
- Rollback that needs no human: a failing canary is aborted by its own metrics, and a canary
  that cannot be measured is aborted too.
- Git describes production: with components registered, `just apply-releases` restores their
  production release lines.
- The capability proves itself (`just drill-canary`) before any tenant app exists, and the
  capstone can reuse the same drill on its own app.

**Non-Goals:**

- Exact traffic percentages (needs a traffic router, for example Gateway API plugin weights).
- Changing OpenChoreo itself. Where it falls short (F4, F7, F8, F13) we work around it inside
  our component type and record the gap.
- Making staging a canary environment. Only `production` canaries.
- Owning Argo Rollouts' ServiceMonitor or Grafana dashboard (add-observability owns both).

## Decisions

### D1. Production is a Rollout that references a replicas-zero Deployment, rendered by our own component type

`platform/progressive-delivery/component-types/rollout-service.yaml` defines ClusterComponentType
`rollout-service` (`workloadType: deployment`). In production it renders the Deployment with
`replicas: 0` and a Rollout with `workloadRef` to it. Elsewhere it renders the Deployment only.

| Option | Verdict |
|---|---|
| **Rollout with `workloadRef` to a replicas-0 Deployment, both rendered by our type (chosen)** | Passes the webhook (F2). The binding is Ready because the Deployment is `Suspended` (F4). Config-hash and restart annotations still reach the pods, because they land on the Deployment template that the Rollout copies (F7). It also matches the capstone policy's documented escape hatch, so no policy change is needed. |
| Rollout with a full pod template, Deployment left out of production with `includeWhen` | Renders, but the production binding never becomes Ready (F4), and config changes no longer roll pods (F7). |
| Rollout with a full template plus a replicas-0 Deployment | Two copies of the pod template, both admitted, can drift apart. The hash annotation lands only on the copy that runs nothing. |
| `workloadType: proxy` carrying a Rollout | Misuses proxy semantics (generic status, no workload view) for a real service. |
| A ClusterTrait on the stock `service` type | The stock type has no security context (the root policy denies it) and uses the shared env ConfigMap (F8). An opt-in trait can be forgotten, and a trait cannot remove the Deployment (F3). |
| Rollout applied by us outside OpenChoreo (overlay) | Kept only as fallback F-A: two sources of truth for one workload. |

The type is our own file. It reuses the structure of the upstream sample `service` type
(Apache-2.0, credited in NOTICE): Service, HTTPRoutes and the file and secret resources are
unchanged, apart from one rule in the external HTTPRoute. We change the Deployment template, the
env handling (D3), the validations, and add the Rollout, the Prometheus scrape NetworkPolicy (D5)
and that rule.

Upstream's external HTTPRoute sends every path under `/<component>-<endpoint>` to the Service.
On this type the same port also serves `/metrics` (D10), and apps such as fastapi-app-template
serve it without authentication. Without a change, anyone who reaches the gateway could read the
build version, per-route error rates and the canary's state: any pod, and any browser page
through the route's CORS `*` filter (issue #9). So the external HTTPRoute gets a first rule that
matches `PathPrefix` `/${metadata.componentName}-${endpoint.key}/metrics` and has no
`backendRefs` and no filters. Gateway API prefers the longest matching prefix, so the gateway
answers that path itself with an error and never forwards it. Prometheus scrapes the pods
directly (D5) and needs no route. An allow-list lost because the type cannot know an app's paths.

### D2. "Production" is decided by the environment name, not by a developer setting

`includeWhen: ${metadata.environmentName == "production"}` on the Rollout, and the same test
in the Deployment's replica expression. `isProduction` is not in the CEL context (F10), and an
`environmentConfigs` switch could be left unset and turned into an admission failure. The
literal appears once in each of the two expressions, and a static test checks both.

### D3. Plain environment variables go inline in the pod template

Upstream routes them through one ConfigMap per component and environment (F8). During a canary
the stable and canary pods would share it: once a configuration-only release lands, any stable
pod started later (after an abort, after an eviction) would run the new values, and that breaks
rollback. The type renders
`env: ${configurations.configs.envs.map(e, {"name": e.name, "value": e.value}) + dependencies.toContainerEnvs()}`
and keeps `envFrom` only for the content-hashed secret env resources. Mounted config files keep
the upstream shared-ConfigMap behaviour, which is documented as a known limit (proposal,
out of scope). Because overrides merge into the same env list (F15), a production
`workloadOverrides` env change also starts a canary; the drill relies on that (D12).

### D4. One shared ClusterAnalysisTemplate, `success-rate`, with a scrape guard

The Rollout references it with `clusterScope: true` and passes four arguments: `namespace`
(`${metadata.namespace}`), `canary-hash` (`valueFrom.podTemplateHashValue: Latest`),
`requests-metric` and `error-filter` (component parameters, D10). The alternative was an
AnalysisTemplate rendered per component, which needs extra agent RBAC, copies the Prometheus
address into every namespace, and lets a release carry its own weaker analysis. The analysis is
platform policy, so it lives in one platform-owned object.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ClusterAnalysisTemplate
metadata:
  name: success-rate
  labels: {app.kubernetes.io/part-of: oss-platform}
spec:
  args: [{name: namespace}, {name: canary-hash},
         {name: requests-metric, value: http_requests_total},
         {name: error-filter, value: 'status=~"5.."'}]
  metrics:
    - name: canary-scraped
      initialDelay: 60s
      interval: 30s
      failureLimit: 1
      successCondition: result[0] >= 1
      provider:
        prometheus:
          address: http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091
          query: |
            count(up{namespace="{{args.namespace}}",rollouts_pod_template_hash="{{args.canary-hash}}"} == 1) or vector(0)
    - name: success-rate
      initialDelay: 60s        # canary pod Ready + 3-4 scrapes at 15s for rate([1m])
      interval: 30s
      failureLimit: 1          # one bad measurement tolerated; the second fails the run
      successCondition: result[0] >= 0.95
      provider:
        prometheus:
          address: http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091
          query: |
            1 - (
              (sum(rate({{args.requests-metric}}{namespace="{{args.namespace}}",rollouts_pod_template_hash="{{args.canary-hash}}",{{args.error-filter}}}[1m])) or vector(0))
              /
              ((sum(rate({{args.requests-metric}}{namespace="{{args.namespace}}",rollouts_pod_template_hash="{{args.canary-hash}}"}[1m])) > 0) or vector(1))
            )
```

Why the success-rate query looks like this: a plain `ok/total` is `NaN` when the canary is idle
(`0/0`), and `or vector(1)` does not replace a `NaN` sample. Filtering the denominator with
`> 0` turns "no traffic" into an empty vector, which `or vector(1)` does replace, and
`or vector(0)` on the numerator covers "no error series yet". So an idle canary scores 1 and
passes. A canary that serves only 500s scores 0 even when no 200 series exists. Stable-hash
series never match.

Why `canary-scraped`: "no series" scores 1 by design, so a canary that Prometheus cannot reach
would pass for ever and a faulty release would be promoted silently. The guard metric counts
canary targets whose `up` is 1; it fails at 0, and two failures (+60 s, +90 s) fail the run
and abort the Rollout. A canary that cannot be measured is therefore aborted, never promoted.

Measurement errors (Prometheus unreachable or a query error) follow Argo's default
`consecutiveErrorLimit: 4`: the run ends in `Error`, which aborts the Rollout. The drill proves
both fail-safe paths on throwaway Rollouts (D12 step 7).

The address is add-observability's Service on 9091. Its `allow-prometheus-api` policy admits
namespace `argo-rollouts` on container port 9090, which is where the Service forwards.

Expected time to an automatic abort with `FAULT_EVERY=2` under 10 req/s: canary Ready in about
15 s, analysis starts at step 1, first measurement at +60 s, second failed measurement at
+90 s. That is about 2 minutes, well inside the 5-minute budget in the spec.

### D5. Metrics: one cluster-wide PodMonitor and one scrape policy per component

- The type labels every pod `oss-platform.dev/scrape: "true"` and names the container port
  `http`. `platform/progressive-delivery/monitoring/podmonitor.yaml` (PodMonitor
  `rollout-service` in `argo-rollouts`, label `app.kubernetes.io/part-of: oss-platform`,
  `namespaceSelector.any: true`, `podMetricsEndpoints: [{port: http, path: /metrics,
  interval: 15s}]`, `podTargetLabels: [rollouts-pod-template-hash]`) gives Prometheus a
  `rollouts_pod_template_hash` label on canary and stable series, including `up`.
  add-observability empties every monitor selector, so no selector label is needed. A
  ServiceMonitor rendered per component lost: it needs agent RBAC for `monitoring.coreos.com`
  (F9), puts one object in each namespace, and cannot tell canary pods from stable pods.
- OpenChoreo's own per-component NetworkPolicy does not admit Prometheus (F13), and projects of
  ClusterProjectType `default` have no platform allowance (only team cells do). So the type
  renders resource `prometheus-scrape` in every environment, as add-observability D9 asks:

  ```yaml
  apiVersion: networking.k8s.io/v1
  kind: NetworkPolicy
  metadata: {name: ${metadata.name}-prometheus-scrape, namespace: ${metadata.namespace}, labels: ${metadata.labels}}
  spec:
    podSelector: {matchLabels: ${metadata.podSelectors}}
    policyTypes: [Ingress]
    ingress:
      - from:
          - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: openchoreo-observability-plane}}
            podSelector: {matchLabels: {app.kubernetes.io/name: prometheus, operator.prometheus.io/name: openchoreo-observability}}
        ports: [{protocol: TCP, port: http}]
  ```

  NetworkPolicies are a union, so this only adds Prometheus on the named `http` port. The agent
  already manages NetworkPolicies (F9). A static test checks that the `from` block equals the one
  in `platform/observability/scrape-access-networkpolicy.yaml`, so the two cannot drift.
- The controller's ServiceMonitor (`monitoring/argo-rollouts`, `honorLabels: true`) and the
  "Argo Rollouts" Grafana dashboard (uid `9zNpieqik`) belong to add-observability (its D8). This
  change ships no copy, because a second monitor would scrape the controller twice, double
  `rollout_info` and break observability's `argo-rollouts-up == 1` check, and a second dashboard
  with the same uid is a provisioning conflict. We verify theirs with `just verify-promql
  rollouts` and a Grafana search (spec "Rollouts metrics come from the observability stack").

### D6. Install from pinned upstream release manifests, kustomize, server-side apply

`just fetch-rollouts` downloads `install.yaml` and `dashboard-install.yaml` for
`ARGO_ROLLOUTS_VERSION` into `${XDG_CACHE_HOME:-~/.cache}/oss-platform/argo-rollouts/<version>/`
(the cache add-observability also uses) and checks their sha256 against
`ARGO_ROLLOUTS_INSTALL_YAML_SHA256` and `ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256` before
moving them into place. A mismatch names the file and both digests and leaves no file.
`scripts/progressive-delivery/render.sh` copies `platform/progressive-delivery/argo-rollouts/`
and the verified files into a `mktemp -d` tree and runs the pinned `kustomize build` there, so
nothing is downloaded into the repository. The kustomization sets namespace `argo-rollouts`,
adds `namespace.yaml` and `dashboard-networkpolicy.yaml`, pins both images by digest
(`images:`), and patches:

- controller: pod `runAsNonRoot: true`, `runAsUser/runAsGroup/fsGroup: 999`, seccomp
  `RuntimeDefault`; container `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`,
  `readOnlyRootFilesystem: true`, requests 50m/128Mi and limits 500m/512Mi (plus the upstream
  1Gi ephemeral-storage limit); `imagePullPolicy: IfNotPresent`;
- dashboard: the same pod and container hardening, an emptyDir on `/tmp` with `HOME=/tmp`,
  requests 10m/32Mi and limits 200m/128Mi, readiness `GET /rollouts/` on 3100; the Service
  becomes `type: NodePort` with `nodePort: 30031` (the foundation's registry row);
- dashboard ClusterRole `argo-rollouts-dashboard`: rules replaced by a read-only set (D7).

`kustomize build … | kubectl apply --server-side --field-manager=oss-platform -f -` is the
only apply path. The standalone `kustomize` binary is pinned once and listed in both `TOOLS_CHECK` and
`TOOLS_SERVER` (server recipes render with it), and used on the workstation, the server and in CI, so the build never depends on kubectl's embedded kustomize.
The Helm chart lost because its metrics Service labels differ from the selector of
observability's ServiceMonitor, it adds a values surface we do not need, and the release
manifests are what the earlier capstone verified. Vendoring the 3 MB `install.yaml` lost to
fetch-and-verify: the checksum gives the same guarantee without repository growth.

### D7. Dashboard: in-cluster, read-only, reached only through the registered tunnel

The dashboard runs as a Deployment behind NodePort 30031, which the foundation publishes on the
server as `127.0.0.1:3100`. `just open-rollouts` on the workstation is `just open-tunnels
rollouts`, so it inherits the foundation's reserved-port and busy-port checks and
`ControlMaster=no`. It survives pod restarts and leaves no process on the server.

Loopback binding protects the dashboard from the network, not from the cluster: its ClusterIP
Service and the NodePort on the node address are reachable from every pod, and upstream lets it
patch any Rollout and Deployment. Two controls close that:

- **Read-only RBAC (the real control).** The ClusterRole patch keeps only `get`, `list` and
  `watch` on `rollouts`, `rollouts/status`, `analysisruns`, `experiments`,
  `analysistemplates`, `clusteranalysistemplates`, `deployments` and `replicasets`, and `list`,
  `watch` on `pods`. Every promote, abort, retry, undo, restart or set-image call through the
  dashboard is refused by the API server. Promote and abort stay on the `just` recipes (D8),
  which act with the operator's kubeconfig. The capstone only needs the dashboard to show the
  Rollout.
- **Ingress policy (defence in depth).** `dashboard-networkpolicy.yaml` selects the dashboard
  pod and admits TCP 3100 only from `ipBlock: {cidr: 0.0.0.0/0, except: [10.42.0.0/16]}` (k3s's
  default cluster CIDR, which the foundation keeps). The k3d load balancer, which forwards the
  host port, is outside the pod network and is admitted. Pods are not, whether they use the
  ClusterIP or the NodePort, because we expect kube-router to filter on the original source
  address before kube-proxy's masquerade rewrites it. Kubelet probes come from the node, which
  kube-router always accepts. This is reasoned, not measured: spike S5 proves the three paths,
  and its fallback is an `ipBlock` for the subnet of Docker network `k3d-oss-platform`, read at
  install time.

The plugin's own `kubectl argo rollouts dashboard` process lost: the foundation rejected
long-running remote processes, and it would need the dedicated kubeconfig on the server's
command line.

### D8. Releases are recorded in git; promote and abort stay imperative

```
releases/<openchoreo-namespace>/<component>/
  production.yaml          # ReleaseBinding <component>-production; spec.releaseName is the release line
  <component>-<hash>.yaml  # cleaned ComponentRelease snapshot (no uid, resourceVersion,
                           # managedFields, ownerReferences, creationTimestamp, generation, status)
```

`production.yaml` sets `environment: production`, `owner`, `releaseName` and
`componentTypeEnvironmentConfigs: {replicas: 4}`. The snapshot keeps production reproducible
after a rebuild, because ComponentReleases are immutable and users may create them (F12). Every
apply uses `kubectl apply --server-side --field-manager=oss-platform`, so re-applying the file
removes fields the same manager added earlier (the drill's overrides, D12).

`apply-release <c> [ns]` first checks the owners: the Component exists, its Project exists, the
Project has a production ProjectReleaseBinding and its cell namespace exists. If one is missing
it fails with a message naming it, before applying anything. `apply-releases` walks `releases/`,
skips each component whose owners are missing with a `WARN` line naming them, applies the rest
(snapshots first, then bindings), and exits non-zero only on a real apply error. A rebuild
therefore restores production once components are registered, and never leaves orphan bindings.

Flow (`release-canary` runs on the workstation, which holds git; the rest is delegated):

1. `just release-canary <component> <release> [namespace]` refuses to run where the cluster
   lives (a local `oss-platform` k3d container), because a record written there is overwritten
   by the next sync. It runs `just export-release` (delegated; it fails if the release does not
   exist, before any file is touched), writes the snapshot, sets `.spec.releaseName` in
   `production.yaml` with yq (in `TOOLS_CHECK`), runs `just apply-release` (delegated; the sync
   carries the new files), and prints the `git add` and `git commit` lines. If the apply fails,
   it prints the `git restore` command for the changed files.
2. OpenChoreo re-renders. The Deployment template changes, the Rollout starts a canary and
   pauses at 25%.
3. `just promote-rollout <component>` or `just abort-rollout <component>` acts on the running
   canary. After an abort, recording the previous release again is the durable rollback, and
   the Rollout goes straight back to Healthy because the template matches the stable
   ReplicaSet.

Rejected: `kubectl argo rollouts set image` (OpenChoreo's next apply reverts it, F6, and git
would no longer describe production). Also rejected: `occ componentrelease generate` in file
mode, which needs every input, including tenant Workloads that live with the app, as files in
this repo. It is worth revisiting with add-team-tenancy.

### D9. The drill uses a platform-owned probe, built and published by CI

`platform/progressive-delivery/probe/` is about 200 lines of Go, standard library only:

- `GET /` returns `{"version": $APP_VERSION, "pod": $HOSTNAME}`. When `FAULT_EVERY=N>0`, the
  Nth, 2Nth, … request (a per-process atomic counter) returns 500 with the same body.
- `GET /health` returns `{"status":"UP","version":…}` and `GET /health/liveness` returns
  `{"status":"UP"}`. Health and metrics paths are never faulted and never counted, so kubelet
  probes cannot dilute the error rate.
- `GET /metrics` serves Prometheus text `http_requests_total{method,path,status}`, where `path`
  is `/` or `other`, and `rollout_probe_build_info{version}`.
- `rollout-probe load -url U (-requests N | -duration D) -rate R -timeout 2s` uses
  `Transport.DisableKeepAlives`, so kube-proxy picks a pod per request, and prints a JSON
  summary `{"requests","errors","status":{…},"version":{…}}`.
- Listens on `PORT` (default 8080) and shuts down gracefully on SIGTERM.

Image: multi-stage `Dockerfile` (`ROLLOUT_PROBE_GO_IMAGE` builder; a `test` stage runs
`gofmt -l`, `go vet` and `go test -coverprofile`, prints the coverage and fails below 80%;
static `CGO_ENABLED=0` build; `ROLLOUT_PROBE_BASE_IMAGE` distroless static nonroot, UID 65532).

Tag: `scripts/progressive-delivery/probe-tag.sh` prints the first 40 hex characters of a sha256
over the probe's tracked files (sorted, path and content) and the two base-image pins. It is
known before commit, changes whenever anything that goes into the image changes, and has the
form the guardrails contract requires for `commit-sha` (40 hex), so the coverage entry can land
in the same pull request. It is a source digest, not a git commit; the docs and the guardrails
data comment say so.

Build and publish (foundation D6: apps are built in CI and pulled from GHCR):

- `just build-rollout-probe` (any machine with Docker) runs the `test` stage, then builds
  `ghcr.io/u-ways/oss-platform/rollout-probe:<tag>` with `--provenance=false --sbom=false`
  (one manifest, so the digest pin is simple), and prints the tag and coverage.
- `.github/workflows/rollout-probe.yml` runs on `push` to any branch touching the probe,
  `versions.env` or the workflow, and on `workflow_dispatch`. `permissions: {}` at the top; job
  `publish` (`contents: read`, `packages: write`, 15-minute timeout) runs `just
  build-rollout-probe`, pushes the tag only if it does not exist (tags are never overwritten),
  and writes `<ref>@<digest>` and the coverage to the job summary. Job `scan` calls the shared
  security workflow (bootstrap D17) with that image as the `container-scan` input (syft and
  grype); its summary gives the critical and high counts. If that workflow is not adopted yet,
  the fallback is grype pinned in `TOOLS_CHECK` and run by the same job; no count is ever
  entered without a scan. This workflow is not a required check, so the `Result` gate is
  unchanged; `check-progressive-delivery` already runs the `test` stage on every pull request.
- `versions.env` pins `ROLLOUT_PROBE_IMAGE=ghcr.io/u-ways/oss-platform/rollout-probe:<tag>@sha256:<digest>`.
  A check fails when the pinned tag differs from `probe-tag.sh`, so a probe change cannot merge
  without a new publish and pin. The same pull request adds `ghcr.io/u-ways/oss-platform/rollout-probe`
  to the guardrails' vulnerability data and `<tag>: <coverage>` to their coverage data.

Fallback F-B (spike S6: the server cannot pull the package anonymously, for example because a
new GHCR package starts private until its owner makes it public): `just import-rollout-probe`
(server) builds with `--provenance=false --sbom=false`, runs `k3d image import -c oss-platform`,
then asserts that `crictl images` inside `k3d-oss-platform-server-0` lists the exact tag,
because k3d can exit 0 after a failed import on Docker's containerd image store
(k3d-io/k3d#1538). If the tag is missing it falls back to `docker save --platform linux/amd64
<tag> | docker exec -i k3d-oss-platform-server-0 ctr -n k8s.io images import -`. The Workload
then uses the tag without digest and `imagePullPolicy: IfNotPresent`, and the ADR records the
exception to foundation D6. The image is lost when the cluster is recreated, so the integration
order runs the import before `apply-drill`.

Why not the template app: that would need two published template versions, a fixed metric
name and `FAULT_EVERY` in another repository by the time this change merges. add-capstone-demo
runs the same drill on the template app (D12). Upstream demo images were rejected: they run as
root, expose no metrics and bring CVEs. A static Go binary on distroless carries no interpreter
or OS libraries into the CVE gate.

### D10. Workload defaults in the type

Parameters (`openAPIV3Schema`): `runAsUser` (default 65534), `readinessPath` (`/health`),
`livenessPath` (`/health/liveness`), `commitSha` (default `""`, pattern `^([0-9a-f]{40})?$`),
`analysis.requestsMetric` (default `http_requests_total`, pattern
`^[a-zA-Z_:][a-zA-Z0-9_:]*$`) and `analysis.errorFilter` (default `status=~"5.."`, pattern
`^[a-zA-Z_][a-zA-Z0-9_]*(=|=~)"[^"{}\\]*"$`). The patterns stop a component from breaking out
of the platform query's selector; which label value counts as an error remains the team's
documented choice. `environmentConfigs`: `replicas` (default 1), `resources` (100m/256Mi
requests and limits, as upstream), `imagePullPolicy` (default `IfNotPresent`).

The container port has no parameter. It is the single HTTP endpoint's port:
`${workload.endpoints.transformList(n, ep, ep.type == "HTTP", ep.port)[0]}`. A separate
parameter could disagree with the endpoint, and then the Service (F14), OpenChoreo's policy
(F13), the probes and the PodMonitor would point at different ports.

- Pod: `runAsNonRoot: true`, `runAsUser` and `runAsGroup` from `runAsUser`, `fsGroup` the same,
  seccomp `RuntimeDefault`, `automountServiceAccountToken: false`; labels
  `oss-platform.dev/scrape: "true"` plus `metadata.podSelectors`.
- Container: `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`,
  `readOnlyRootFilesystem: true`; emptyDir `tmp` on `/tmp`; port `{name: http,
  containerPort: <endpoint port>}`; readiness and liveness `httpGet` on port `http`;
  readiness with `timeoutSeconds: 3`, because an app's `/health` may wait up to about 2 s on a
  slow dependency check and should then report a warning rather than leave service (the
  fastapi-app-template readiness contract, issue #7), and `allowedTraits: []` leaves teams no
  `health-probes` trait to change it; liveness keeps Kubernetes' defaults; `resources` and
  `imagePullPolicy` from the environment configuration.
- `commit-sha` (Deployment and Rollout `metadata.annotations`): `parameters.commitSha` when
  set, otherwise the image tag when the reference, with any `@digest` removed, ends in `:` and
  exactly 40 lower-case hex characters, otherwise `oc_omit()`. With `ref` standing for
  `workload.container.image.split("@")[0]`:
  `${parameters.commitSha != "" ? parameters.commitSha : (ref.matches(':[0-9a-f]{40}$') ? ref.substring(size(ref) - 40) : oc_omit())}`.
  `ref` is written out in full, because OpenChoreo's CEL environment has no `cel.bind`. The
  Workload's own `commit-sha` annotation is not read (F10), so the image tag is authoritative;
  osp-cli already tags images with the full commit SHA. A short SHA, `latest` or a registry
  port never match, so the annotation is absent and the coverage policy denies the release
  loudly.
- `preRenderValidations`: at least one endpoint (as upstream); exactly one HTTP endpoint
  (`size(workload.endpoints.transformList(n, ep, ep.type == "HTTP", n)) == 1`, message "a
  rollout-service needs exactly one HTTP endpoint; it serves traffic, probes and metrics");
  its `port` equals its `targetPort`
  (`workload.endpoints.all(n, ep, ep.type != "HTTP" || ep.port == ep.targetPort)`, because
  OpenChoreo's policy opens `port` on the pod, F13); the upstream gateway checks for external
  and internal endpoints; and
  `${metadata.environmentName != "production" || environmentConfigs.replicas >= 4}` with the
  message "production canaries need at least 4 replicas so each 25% step moves a whole pod".
- `allowedTraits: []` (no autoscaler can grab the replicas-0 Deployment), `allowedWorkflows: []`
  (images come from app CI).

Rollout resource outline (id `rollout`, `includeWhen` production; flow style here for
brevity, block style in the real file so the `${…}` values parse as plain scalars):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Rollout
metadata: {name: ${metadata.name}, namespace: ${metadata.namespace}, labels: ${metadata.labels},
           annotations: {commit-sha: <D10 expression>}}
spec:
  replicas: ${environmentConfigs.replicas}
  revisionHistoryLimit: 3
  selector: {matchLabels: ${metadata.podSelectors}}
  workloadRef: {apiVersion: apps/v1, kind: Deployment, name: ${metadata.name}, scaleDown: never}
  strategy:
    canary:
      steps: [{setWeight: 25}, {pause: {}}, {setWeight: 50}, {pause: {duration: 30s}},
              {setWeight: 75}, {pause: {duration: 30s}}]
      analysis:
        templates: [{templateName: success-rate, clusterScope: true}]
        startingStep: 1
        args: [{name: namespace, value: ${metadata.namespace}},
               {name: canary-hash, valueFrom: {podTemplateHashValue: Latest}},
               {name: requests-metric, value: ${parameters.analysis.requestsMetric}},
               {name: error-filter, value: ${parameters.analysis.errorFilter}}]
```

The type never renders `spec.paused`, so `promote` keeps sole ownership of it (F6). The
Deployment's `replicas` is `${metadata.environmentName == "production" ? 0 : environmentConfigs.replicas}`.

### D11. OpenChoreo agent RBAC

`platform/progressive-delivery/openchoreo/cluster-agent-rbac.yaml`: ClusterRole
`oss-platform:cluster-agent-rollouts` with `argoproj.io` `rollouts` get, list, watch, create,
update, patch and delete, bound by ClusterRoleBinding to ServiceAccount
`openchoreo-data-plane/cluster-agent-dataplane`. We use a separate role rather than editing
the chart's ClusterRole, so chart upgrades do not wipe it. NetworkPolicies need nothing new (F9).

### D12. The drill

`just drill-canary [component] [namespace]` defaults to `rollout-drill` in `default`, so
add-capstone-demo can call it for its own app. `DRILL_PATH` (default `/`) and
`DRILL_VERSION_KEY` (default `APP_VERSION`) adapt the load and the version check to another app.
Every canary is a `workloadOverrides.container.env` change on the live production
ReleaseBinding (F15), built in memory from the committed `releases/<ns>/<c>/production.yaml` and
applied with the same field manager as `apply-release`. The drill never edits the Workload or
any file, and re-applying the committed record removes every override.

**Drill project.** `platform/progressive-delivery/drill/project.yaml` holds Project
`rollout-drill` (`spec.type: {kind: ClusterProjectType, name: default}`, pipeline `default`) and
ProjectReleaseBindings `rollout-drill-development` and `rollout-drill-production` (labels
`openchoreo.dev/project` and `openchoreo.dev/environment`, as upstream). Without them OpenChoreo
creates no cell namespace (F16). `component.yaml` and `workload.yaml` hold Component
`rollout-drill` (`deployment/rollout-service`, `autoDeploy: true`, `runAsUser: 65532`) and its
Workload (image token `@@ROLLOUT_PROBE_IMAGE@@`, endpoint `http` HTTP 8080 with no extra
visibility, `APP_VERSION=1.0.0`, `FAULT_EVERY=0`). `just apply-drill` substitutes the image,
applies them, waits until the development binding is Ready, and checks that both
`dp-default-rollout-drill-*` namespaces exist with their `openchoreo.dev/environment` labels.
`just delete-drill` removes the Component, Workload, bindings and Project; the committed record
stays. The drill project is persistent (its baseline is in git), so it does not carry the
`oss-platform.dev/verify` label that the capstone sweeps; throwaway objects do (the fail-safe
namespace, load Jobs, and the `cs-*` components of task 5.9).

**Traffic.** A short-lived Job in the component's production namespace runs `rollout-probe
load` (the same image, so no extra image needs scan data) against
`http://<component>.<namespace>.svc.cluster.local:<port><DRILL_PATH>`, with
`ttlSecondsAfterFinished: 300`, `automountServiceAccountToken: false` and the probe's non-root
security context. OpenChoreo's policy admits same-namespace pods on the endpoint port (F13). A
`kubectl port-forward` would pin every request to one pod and hide the split.

**Runner.** `scripts/drill-canary.sh` sources `scripts/lib/`, calls `require_cluster`, and runs
`python3 -B scripts/progressive-delivery/drill.py` (standard library). `kube.py` is the only place
that starts `kubectl` or `kubectl-argo-rollouts`: it refuses to run unless `KUBECONFIG` is the
dedicated file, and it adds `--context k3d-oss-platform` to every call. Each step prints a
`PASS`/`FAIL` line in report.sh's format and appends a JSON row when `VERIFY_ROWS` is set.

| Step | Action | Pass when (timeout) |
|---|---|---|
| 0 | `verify-progressive-delivery`; `just verify-policies --require-rollouts`; for `rollout-drill`, `apply-drill`; `apply-release <c> <ns>` (on the very first run, before a record is committed, the latest development release is bound in memory and the drill prints the `release-canary` command that records it) | baseline Rollout Healthy 4/4 (240 s); no Gatekeeper audit violations in the namespace; a server dry-run of a plain 1-replica Deployment there is denied by `production-requires-argo-rollouts` |
| 1 | Override `APP_VERSION=1.1.0` | Paused, step index 1, 1 canary + 3 stable Ready (180 s); a 200-request load gives a `1.1.0` share in [0.10, 0.40]; then a 180 s load at 5 req/s while paused leaves the AnalysisRun `Running` with at least 3 successful measurements of each metric and none failed |
| 2 | `promote-rollout` | Healthy, 4/4 on `1.1.0` (180 s); a 40-request load returns only `1.1.0` |
| 3 | Override `APP_VERSION=1.2.0`, then `abort-rollout` | Paused at 25% (180 s); after abort `status.abort=true`, phase Degraded, 4 stable pods on `1.1.0` (60 s) |
| 4 | Override back to `1.1.0` | Healthy without a new canary (60 s) |
| 5 | Override `APP_VERSION=1.2.0`, `FAULT_EVERY=2` with a 240 s load at 10 req/s | AnalysisRun `Failed` on `success-rate` and the Rollout aborted (300 s); then a 40-request load returns only status 200 on `1.1.0` |
| 6 | Override back to `1.1.0` | Healthy (60 s) |
| 7 | Fail-safe, in throwaway namespace `pd-failsafe-<6 hex>` (labelled `oss-platform.dev/verify=progressive-delivery`, outside guardrail scope): two plain Rollouts with the probe image and the same steps, each updated once after Healthy. (a) pods without the scrape label, real `success-rate`; (b) a namespaced copy of the template pointing at `http://127.0.0.1:9` with `interval: 5s` and no initial delay | (a) AnalysisRun `Failed` on `canary-scraped` and Rollout aborted (180 s); (b) AnalysisRun `Error` and Rollout aborted (120 s); namespace deleted |
| 8 | Evidence | the dashboard API on `127.0.0.1:3100` lists the Rollout Healthy with strategy Canary; a dashboard `PUT …/promote` is refused and the Rollout is unchanged; `promql.sh query --via apiserver`: `rollout_info{namespace,name,strategy="canary"}` is exactly one series, `rollout_info_replicas_available` = 4, canary `up` series were seen for two hashes; `just verify-promql rollouts` and `just verify-promql production` pass |
| finally | Re-apply the committed record, or the in-memory first-run baseline (either removes the overrides); `retry` if still aborted; `promote --full`; wait Healthy; delete any fail-safe namespace | always runs; a failure here also fails the drill |

The drill writes `.evidence/progressive-delivery/<UTC timestamp>.md` (gitignored), which
add-capstone-demo collects. Bootstrap's `--delete-after` sync keeps gitignored server paths, and
a test proves `.evidence/` survives `sync-server`.

### D13. Recipes and file layout

Recipes live in `just/progressive-delivery.just`, imported by the root `justfile`. Server
recipes carry `[group('server')]`, `[group('progressive-delivery')]` and
`[positional-arguments]`, and their body is `@scripts/on-server.sh {{ recipe_name() }} "$@"`.
Each has an executable `scripts/<recipe>.sh` (the path `on-server.sh` resolves): bash with
`set -euo pipefail` that sources `scripts/lib/`, calls `require_cluster` before touching the
cluster, and calls helpers in `scripts/progressive-delivery/`. Verify rows go through
`report.sh`.

| Recipe | Groups | Does |
|---|---|---|
| `fetch-rollouts` | progressive-delivery (any) | download and sha256-verify the upstream manifests into the cache |
| `install-rollouts` | server | fetch, render, server-side apply, wait for CRDs Established and both Deployments |
| `apply-rollout-service` | server | agent RBAC, ClusterAnalysisTemplate, PodMonitor, then the ClusterComponentType (server dry-run first) |
| `install-progressive-delivery` | server | `install-rollouts` then `apply-rollout-service`; appended to `create-platform` (add-openchoreo-core) after `install-observability` and its `install-falco` re-run |
| `build-rollout-probe` | progressive-delivery (any with Docker) | test stage, image build, print tag and coverage (CI publishes) |
| `get-rollout c [ns]` / `promote-rollout c [ns]` / `abort-rollout c [ns]` | server | find the single production Rollout by `openchoreo.dev/{namespace,component,environment}` labels and run the plugin |
| `list-releases c [ns]` | server | ComponentReleases with image, age and the environments bound to each |
| `export-release c r [ns]` | server | print a cleaned ComponentRelease snapshot on stdout, or fail if missing |
| `apply-release c [ns]` / `apply-releases` | server | owner checks, then snapshots and bindings from `releases/` (D8) |
| `release-canary c r [ns]` | workstation | D8 flow; refuses to run on the server |
| `open-rollouts` | workstation | `just open-tunnels rollouts` |
| `apply-drill` / `delete-drill` | server | drill project, bindings, component and workload (D12) |
| `drill-canary [c] [ns]` | server | D12 |
| `verify-progressive-delivery` | server | read-only rows (spec), registered as a `rows` layer in `just verify` |
| `check-progressive-delivery` | check | offline tests (D14), a dependency of `check` |

`import-rollout-probe` (server) exists only if fallback F-B is taken.

```
just/progressive-delivery.just
platform/progressive-delivery/
  argo-rollouts/{kustomization.yaml, namespace.yaml, dashboard-networkpolicy.yaml, patches/*.yaml}
  analysis/success-rate.yaml
  component-types/rollout-service.yaml
  openchoreo/cluster-agent-rbac.yaml
  monitoring/podmonitor.yaml
  probe/{go.mod, main.go, server.go, load.go, *_test.go, Dockerfile, README.md}
  drill/{project.yaml, component.yaml, workload.yaml, load-job.yaml, failsafe/*.yaml}
scripts/<recipe>.sh                       one per server recipe, plus release-canary.sh
scripts/progressive-delivery/{lib.sh, fetch.sh, render.sh, releases.sh, verify-lib.sh,
  probe-tag.sh, kube.py, drill.py}
.github/workflows/rollout-probe.yml
releases/{README.md, default/rollout-drill/{production.yaml, rollout-drill-<hash>.yaml}}
tests/progressive-delivery/{*.bats, test_*.py, promql/, fixtures/}
docs/progressive-delivery.md
docs/adr/NNN-production-canary-through-workloadref.md   # next free number
```

### D14. Offline tests in `just check`

`check-progressive-delivery` runs, with no cluster and no kubeconfig:

- `python3 -m unittest discover -s tests/progressive-delivery -t .` (standard library only). YAML is read through `yq -o=json`, because the standard library has
  no YAML parser:
  - `test_component_type.py`: exactly one Deployment; Rollout `includeWhen` and replica
    expression mention `production`; exact steps; `workloadRef` name equals the Deployment name;
    `scaleDown: never`; analysis reference and four arguments; no `spec.paused`; inline env and
    no env ConfigMap resource; container port from the HTTP endpoint and the two port
    validations; every security default; readiness `timeoutSeconds: 3`; parameter patterns
    (and negative cases for `requestsMetric` and `errorFilter`); the `prometheus-scrape` policy
    rendered in every environment with a `from` block equal to observability's canonical file;
    the external HTTPRoute's first rule for `/metrics` with no `backendRefs` (D1);
    `allowedTraits: []`; no ServiceMonitor or Grafana dashboard anywhere under
    `platform/progressive-delivery/`.
  - `test_analysis_query.py`: reads the committed ClusterAnalysisTemplate, substitutes the
    arguments, writes a promtool unit-test file with `promql_expr_test` cases (idle, no series,
    50% errors, only errors, stable-only errors, a custom metric name; canary scraped, canary
    not scraped, no target) and runs `promtool test rules` with observability's pinned promtool.
  - `test_drill_logic.py` (split bounds, load-summary and status parsing, step timeouts, the
    restore decision table, override building) and `test_kube.py` (every argv carries
    `--context k3d-oss-platform`; a foreign `KUBECONFIG` is refused).
- bats: `releases.bats` (snapshot cleaning, `releaseName` edit, unknown release leaves files
  untouched, `apply-releases` skips unregistered components with a WARN), `lib.bats` (Rollout
  discovery with zero, one and two matches), `release-canary.bats` (refuses on the server),
  `verify.bats` (one row per check id), `kustomize.bats` (pinned `kustomize build` with the
  cached manifests: digests, security contexts, `nodePort: 30031`, read-only dashboard rules,
  dashboard policy, namespace), `probe-pins.bats` (pinned tag equals `probe-tag.sh`; the tag has
  a coverage entry of at least 80 and the image key has scan data), `evidence-sync.bats`
  (`.evidence/` survives bootstrap's `sync_rsync_args`).
- `gator test` with the root-prevention template and constraint against the kustomize output
  placed in a production-labelled fixture namespace (spec "Rollouts components would pass the
  workload guardrails").
- `docker build --target test` of the probe (gofmt, vet, tests, 80% coverage floor).

### Versions

New keys in `versions.env`:

| Key | Value |
|---|---|
| `ARGO_ROLLOUTS_INSTALL_YAML_SHA256` | `b8280994791eaee7eb91c8b84450efcc6e0292fca5aafc18c1b0ebc5d18dbefe` |
| `ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256` | `0f864c3c41dfefbe545cb1fcbff7025fbec685150f7fb3a3a013fee915ee1c9d` |
| `ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST` | `sha256:2a395642ea411ae7b09274a560c3934b16134dfe36f5ffaaa6054c8a21a2eecf` |
| `ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST` | `sha256:800b189be3d9efedeb0fdc6d38169ec02198f51c71a6669c54dc97226d64ce2d` |
| `KUSTOMIZE_VERSION` | `5.8.3` (asset `kustomize_v5.8.3_linux_amd64.tar.gz`; `TOOLS_CHECK` and `TOOLS_SERVER`, one `install-tools.sh` row) |
| `KUSTOMIZE_SHA256_LINUX_AMD64` | `cb9e31198d3f63b44848bd0afc4c8efc56e6cfef9c93a4a39a211940e6decd61` |
| `ROLLOUT_PROBE_GO_IMAGE` | `golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280` |
| `ROLLOUT_PROBE_BASE_IMAGE` | `gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5` |
| `ROLLOUT_PROBE_IMAGE` | `ghcr.io/u-ways/oss-platform/rollout-probe:<tag>@sha256:<digest>`, written by task 2.5 from the first publish |

Reused keys, not redefined here: `ARGO_ROLLOUTS_VERSION` and
`KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64` (add-platform-foundation), `PROMTOOL_VERSION` and its
checksum (add-observability), `GATEKEEPER_VERSION` for gator (add-platform-foundation,
add-policy-guardrails), `OPENCHOREO_VERSION` (add-openchoreo-core) and
`ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256`, the Grafana JSON checksum (add-observability). Every
checksum key uses bootstrap's platform suffix `_LINUX_AMD64` (its installer maps `uname -m`
`x86_64` to `AMD64`, and `check-versions` enforces it).

This design was checked against OpenChoreo `v1.3.3`. A different 1.3.x patch needs F2, F4, F8,
F13 and F15 re-checked (task 1.1, then spike 4.1).

### Spikes and fallbacks

| Spike (task) | Question | Fallback if the answer is no |
|---|---|---|
| S1 (4.1) | Does the v1.3.x webhook accept `rollout-service`, does it render Deployment `replicas: 0` plus the Rollout for a production binding with `pause: {}` preserved, and does the agent apply it once D11 is bound? Do the CRDs, `workloadRef`, informers and AnalysisRuns behave on k3s v1.36.6, with no deprecated-API or watch errors in the controller log over the whole spike? | **F-A overlay**: the type keeps the replicas-0 Deployment in production; `apply-release` also renders `releases/<ns>/<c>/rollout.yaml` from a checked-in template (same spec as D10, with the namespace and name looked up from OpenChoreo labels) and applies it with our field manager. For a 1.36 incompatibility: a reviewed versions change that pins k3s to the newest minor Argo Rollouts supports (cluster recreate), or moves to Argo Rollouts v1.11 once it is stable. |
| S2 (4.2) | Does a configuration-only release, and a production `workloadOverrides` env change, create a new pod-template hash, and do stable pods keep the old values after an abort scales them up (D3)? | Make configuration changes image-only for production (document it), add a pre-render validation that rejects env-only differences, and let CI publish one probe tag per drill version (build argument) so the drill switches images instead of env. |
| S3 (4.3) | Do the rendered labels (F11) find the Rollout, do both drill cell namespaces appear, can a Job in the production namespace reach the Service, and is the canary scraped (`up` = 1) through OpenChoreo's policy plus ours? | Copy the namespace's `openchoreo.dev/*` labels onto the Job pod; if still blocked, run the load from the gateway host port that add-openchoreo-core publishes. If `up` stays 0, read the drop with kube-router's logs and widen `prometheus-scrape` to the Prometheus pod IP range only. |
| S4 (4.1) | Do the CEL forms used by D10 compile in OpenChoreo's environment: four-argument `transformList`, two-variable `all`, `split`, `matches`, `oc_omit()` inside an annotations map? | Container port from a `port` parameter guarded by `${workload.endpoints.exists(n, ep, ep.port == parameters.port && ep.port == ep.targetPort)}`; `commit-sha` only from the `commitSha` parameter, with a validation that it is set in production. |
| S5 (3.3) | Does the dashboard policy admit the k3d load balancer (tunnel works) and kubelet probes, and refuse a pod using the ClusterIP and a pod using `<node IP>:30031`? | `ipBlock` for the `k3d-oss-platform` Docker subnet, read at install time. If pods still reach it through the NodePort, the read-only ClusterRole remains the control: the docs say so, and a recorded delta narrows the spec scenario "Pods cannot reach the dashboard" to the ClusterIP path before implementation continues. |
| S6 (2.5) | Can the server pull the CI-published probe anonymously from GHCR? | The owner makes the package public once in its settings (documented); until then fallback F-B (D9). |

## Risks / Trade-offs

- [OpenChoreo's portal and `occ` show production as "suspended", because the primary workload
  is the replicas-0 Deployment and the pods belong to the Rollout] → Document it in
  `docs/progressive-delivery.md`. `get-rollout` and the Rollouts dashboard are the production
  views. An upstream Rollout health check is a follow-up outside this change.
- [The split follows replica counts, so 25% is 1 of 4 pods, not an exact traffic weight] →
  The spec asserts 10-40% over 200 new-connection requests; with p = 0.25 that is more than
  four standard deviations from either bound.
- [Analysis is only as good as the app's metrics. An app that is scraped but exposes no request
  counter scores 1 for ever (idle) and is never auto-aborted] → `canary-scraped` catches the
  unreachable case. The request counter is part of the documented workload contract, and
  add-capstone-demo checks the template app's series exist. Quiet canaries are not aborted, by
  design.
- [A component can weaken its own rollback with an `errorFilter` that never matches] → The
  patterns prevent selector break-outs; the label value is a team-owned, reviewed choice, stated
  in the docs.
- [Mounted config files are still shared between stable and canary (F8)] → Documented limit,
  and the drill uses env only. A content-hashed file ConfigMap is a follow-up.
- [The dashboard has no authentication] → Read-only RBAC, an ingress policy that refuses pods,
  a loopback-only host port and the ssh tunnel. The docs state that promote and abort happen
  only through the recipes.
- [The metrics rule (D1) matches the path as sent. The app may decode a percent-encoded
  `/metrics` (`/%6Detrics`; uvicorn does, issue #9), which would pass the rule] → Task 6.6 sends
  that path through the gateway. The data-plane gateway is kgateway at `KGATEWAY_VERSION`
  (2.3.11, owned by the archived add-openchoreo-core), and none of its policy CRDs has a
  path-normalisation setting, so the fallbacks are, in order:
  1. A second rule with no `backendRefs` and a `RegularExpression` path match for every
     percent-encoded spelling,
     `/${metadata.componentName}-${endpoint.key}/(m|%6[dD])(e|%65)(t|%74)(r|%72)(i|%69)(c|%63)(s|%73)(/.*)?`.
     Gateway API leaves the precedence of regular expressions against prefixes to the
     implementation, so 6.6 is run again, the rule that wins is recorded in "Verified behaviour",
     and 5.3's static test gains the rule.
  2. If the upstream prefix rule still wins, the only fallback left is the template's separate
     metrics port (u-ways/fastapi-app-template#6). It changes the agreed scrape-port contract
     (D5, D10), so it needs its own oss-platform change. Until that lands, the encoded-path leak
     is a known limit in `docs/progressive-delivery.md` and in "Verified behaviour", and a
     recorded delta narrows the scenario "Encoded metrics path not served" to that limit before
     6.6 is ticked.

  With an endpoint `basePath` other than `/`, the rule also hides the app's own
  `<basePath>/metrics`; the docs say so.
- [A cluster rebuild runs `apply-releases` before components are registered] → Owner checks
  skip them with a WARN; snapshots embed the type spec they were cut with (F12), so registered
  components render without waiting for the live type.
- [OpenChoreo's re-apply could reset fields Argo writes] → Only `status`, `spec.paused` and an
  annotation are written outside our render (F6), and none of them is rendered. S1 watches for
  revision churn over two reconcile intervals.
- [`FAULT_EVERY` timing depends on scrape and rate windows] → 15 s scrape, `rate[1m]`, 60 s
  initial delay, `failureLimit: 1`. Expected abort is about 2 minutes against a 5-minute
  budget, and the drill generates its own traffic.
- [Argo Rollouts v1.10.2 targets client-go 0.34 on a 1.36 cluster] → S1 records behaviour and
  controller logs; the fallback is a reviewed version change.
- [Platform images in `argo-rollouts` have no scan data] → The namespace is excluded by the
  guardrails' Gatekeeper `Config` (their D3). We prove root prevention offline with gator and
  record that CVE and coverage checks do not apply to platform namespaces.
- [The probe tag is a source digest, not a git commit] → It has the contract's form and is
  stated as such in the docs and in the coverage data comment.
- [Upstream CRD size grows past server-side apply limits in a later version] → Pinned version.
  Upgrades are a reviewed change of the versions file with `install-rollouts` re-run.

## Migration Plan

1. Land after add-observability. `just install-progressive-delivery` is additive: no existing
   workload changes, because nothing uses `rollout-service` yet.
2. Publish the probe (CI), pin it, then on the server: `just apply-drill`, `just
   apply-releases`, `just drill-canary`; record the drill's baseline with `just release-canary`
   from the workstation and commit it.
3. A fresh cluster runs `install-progressive-delivery` → (`import-rollout-probe` only under
   F-B) → `apply-drill` → `apply-releases` → `drill-canary`.
4. add-osp-cli sets `OSP_COMPONENT_TYPE` to `deployment/rollout-service`. add-capstone-demo
   records the capstone app's production release with `release-canary` and runs
   `drill-canary capstone-api <namespace>`.
5. Rollback of this change: `just delete-drill`; delete the ClusterComponentType (only if no
   Component uses it), the ClusterAnalysisTemplate, the PodMonitor and the agent RBAC; then
   delete the rendered Argo Rollouts objects (CRDs last, which deletes every Rollout).
   Production Deployments stay at `replicas: 0`, so move components to another type first or
   production serves nothing.

## Open Questions

- Should the drill's baseline release record stay in `releases/` after add-capstone-demo
  commits the capstone app's record? Keeping it costs 4 small pods. This can be decided in
  add-capstone-demo without changing anything here.

## As built (2026-12-01)

The implementation follows the decisions above. Where the merged layers or a spike disagreed,
the merged files and the measurements won, and this section records how:

- **Script layout.** Bootstrap's contract for later changes is `scripts/<capability>/` with
  `tests/<capability>/` (spec "Contract for later changes"), so every recipe's script is
  `scripts/progressive-delivery/<recipe>.sh`, not `scripts/<recipe>.sh` as D13 wrote;
  `on-server.sh` resolves the single `scripts/*/<recipe>.sh`. Server recipes carry
  `[group('progressive-delivery')]` and `[group('server')]` (the spec allows several groups).
- **CEL typing (S4).** The webhook type-checks every expression, and OpenChoreo's helpers return
  typed lists (`list(EnvVarEntry)`, `list(VolumeMountEntry)`, `list(VolumeEntry)`) that `+` will
  not join with a list of maps. The type wraps each operand in `dyn()`; every other D10 form
  (four-argument `transformList`, two-variable `all`, `split`, `matches`, `substring`,
  `oc_omit()` inside an annotations map) compiled as written. The type uses
  `preRenderValidations` (the field `validations` is deprecated in v1.3.3).
- **Probe warm-up.** The first drill run lost 1 of 200 requests of a new load Job: kube-router
  admits a new pod's address into the destination's policy a moment after the pod starts. The
  probe's load mode gained `-warmup D` (retry the URL until it answers, uncounted), the drill
  passes it, and the probe was republished and re-pinned; the share check itself is unchanged.
- **Probe tag inputs.** The tag hashes the files that build the image (`Dockerfile`,
  `.dockerignore`, `go.mod`, the Go files), so a README edit does not force a republish; the
  check is `check-progressive-delivery`'s `probe-pins` plus `tests/progressive-delivery/probe-pins.bats`.
- **Package visibility (S6).** The package published from this public repository's workflow
  inherited public visibility: the server pulled it anonymously on the first try, so fallback
  F-B (`import-rollout-probe`) was not built.
- **Release records.** `apply-release` applies the snapshot that `production.yaml` names, then
  the binding. A snapshot stays in the folder only while its release can still be admitted (the
  guardrails hold scan and coverage data for its image); git history keeps the older ones, and
  `releases/README.md` describes rolling back to a release that exists only in git. Snapshots are
  written as the cluster returns them, so `.yamllint.yaml` ignores them (not `production.yaml`).
  Because yamllint skips them and they are long, `validate_record` (one document per file, the
  expected kind, name, namespace, environment and owner, a DNS-label `releaseName`) runs before
  every apply and offline in `check-progressive-delivery releases`. The snapshots are public, so
  `release-canary` refuses a release whose plain variable names look like credentials.
- **Drill.** The second fail-safe Rollout is derived from `drill/failsafe/rollouts.yaml` in
  `drill.py` (YAML anchors cannot cross documents), and step 7 also proves S5 on every run
  (`dashboard-pods-refused`). Unit tests run with `python3 -m unittest discover -s
  tests/progressive-delivery` (a hyphenated folder cannot be a package for `-t .`). After review:
  the drill merges its env into the record's own `workloadOverrides` (and waits for the record's
  overrides too), so a record that configures production that way is restored exactly; SIGHUP
  and SIGTERM fail the current check, so the restore still runs (a dropped `ssh -t` session does
  not reach the drill at all: just, the session's leader, takes the hang-up, and the drill runs
  on and restores at its end); and
  step 0 runs `verify-progressive-delivery --skip production-rollouts-healthy`, because
  `baseline-healthy` judges and recovers the drill's own Rollout and another component's paused
  canary is no reason to refuse. `test_drill_run.py` runs `Drill.run()` against a fake cluster.
- **Dashboard reachability (S5).** The ClusterIP and `<node IP>:30031` refuse pods, but a pod
  reaches the dashboard through the k3d load-balancer container's address, which the policy
  must admit because the tunnel arrives from it. As S5's risk row says, the requirement and its
  scenario were narrowed to the ClusterIP and the node port, and a scenario now states that the
  load-balancer path is read-only (the read-only role is the control there).
- **Production CORS.** The upstream route's CORS filter (any origin) is rendered only outside
  production: the item is one expression that returns `oc_omit()` in `production`.
- **Checksum mismatch.** `fetch.sh` verifies each manifest on its own, so a mismatch of the
  second keeps the verified first; the scenario says that the mismatching manifest is not kept.
- **Bring-up order.** add-runtime-security is not merged, so `create-platform` has no
  `install-falco` yet; `install-progressive-delivery` follows `install-observability`, with a
  comment where Falco's second run goes.
- **ADR file name.** The ADR index's rule (title the ADR with the decision as an imperative)
  gives `docs/adr/011-ship-production-as-a-canary-through-workloadref.md`.
