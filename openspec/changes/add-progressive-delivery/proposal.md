# Proposal

## Why

Production releases on the platform are all-or-nothing today: OpenChoreo renders a plain
Deployment, so a bad image reaches every user at once and the capstone policy "production
workloads must use an Argo Rollout" (add-policy-guardrails) leaves no compliant way to ship.
We need canary releases that pause for a human, roll back on their own when the new version
fails or cannot be measured, and are recorded in git, so the capstone's core flow
(policy-compliant canary, promote, abort, automatic rollback, dashboard and Prometheus
evidence) works end to end on the platform.

## What Changes

- Install Argo Rollouts **v1.10.2** (`ARGO_ROLLOUTS_VERSION`, already pinned by the foundation
  for the plugin) from the upstream release manifests, cached outside the repository, verified
  by sha256 and applied with **server-side apply** (the `rollouts` and `analysisruns` CRDs
  exceed the 262 144-byte client-side annotation limit). The controller and dashboard are
  hardened to pass the root-prevention guardrail (explicit non-root UID, dropped capabilities,
  read-only root filesystem, images pinned by digest).
- Make the Rollouts dashboard **read-only** (its upstream role can patch any Rollout and
  Deployment) and refuse ingress from pods. It is published through the foundation's existing
  port registry row (NodePort 30031 on `127.0.0.1:3100`) and opened with
  `just open-rollouts` (`just open-tunnels rollouts`).
- Add an OpenChoreo **`rollout-service` ClusterComponentType** (workload type `deployment`).
  In `development` and `staging` it renders a hardened Deployment. In `production` it renders
  the same Deployment at `replicas: 0` as the pod-template holder plus an
  `argoproj.io/v1alpha1` **Rollout** that references it with `spec.workloadRef`, with the
  canary steps 25% / pause until promoted / 50% / 30 s / 75% / 30 s and background analysis.
  Plain configuration variables are rendered inline in the pod template so stable and canary
  pods never share a mutable ConfigMap. The container port comes from the workload's HTTP
  endpoint, and `commit-sha` comes from a 40-hex image tag.
- Render a per-component **Prometheus scrape NetworkPolicy** from the type, because
  OpenChoreo's own component policy does not admit Prometheus; it matches add-observability's
  canonical scrape-access policy.
- Grant OpenChoreo's data-plane cluster agent permission to manage `argoproj.io` Rollouts
  (its stock role does not include them).
- Add a **`success-rate` ClusterAnalysisTemplate** on add-observability's Prometheus: a scrape
  guard that aborts a canary Prometheus cannot see, and a NaN-safe success-rate query over the
  canary's own pods (selected by `rollouts-pod-template-hash`) that scores an idle canary as
  healthy and aborts the Rollout automatically when the success rate drops below 95%. A
  cluster-wide PodMonitor scrapes `rollout-service` pods with that label attached.
- Consume, and verify, add-observability's Argo Rollouts ServiceMonitor (`honorLabels: true`)
  and Grafana dashboard. This change ships no copy of either.
- Record production releases in git: one `ReleaseBinding` file per production component under
  `releases/`, plus a cleaned snapshot of each released `ComponentRelease`. Re-applying them
  skips components that are not registered yet. Promote and abort stay imperative because
  they act on a running canary, not on desired state.
- Add `just` recipes, following the repository's delegation rules (`server` recipes run through
  `scripts/on-server.sh` with a `scripts/<recipe>.sh`): `fetch-rollouts`, `install-rollouts`,
  `apply-rollout-service`, `install-progressive-delivery`, `build-rollout-probe`,
  `release-canary`, `export-release`, `apply-release`, `apply-releases`, `list-releases`,
  `get-rollout`, `promote-rollout`, `abort-rollout`, `open-rollouts`, `apply-drill`,
  `drill-canary`, `delete-drill`, `verify-progressive-delivery` and
  `check-progressive-delivery`.
- Add `rollout-probe`, a tiny platform-owned HTTP service (Go standard library, distroless,
  non-root) with deterministic fault injection (`FAULT_EVERY=N`), Prometheus request metrics
  and a no-keep-alive load mode. CI builds it, scans it and publishes it to GHCR under a
  content-addressed 40-hex tag, and the versions file pins it by digest.
- Add the canary drill, parameterised by component so the capstone can reuse it, and its
  evidence: Healthy 4/4 under all policies, pause at 25% with about 1 in 4 requests on the new
  version and a healthy analysis, promote to 100%, manual abort, automatic abort through
  analysis, both fail-safe aborts, the dashboard API listing the Rollout, and `rollout_info`
  in Prometheus.
- Add an ADR (production canary through a replicas-zero Deployment and `workloadRef`) and an
  operator guide, `docs/progressive-delivery.md`.

## Capabilities

### New Capabilities

- `progressive-delivery`: how production workloads are released progressively. It covers
  installing and hardening Argo Rollouts, the `rollout-service` component type that makes
  OpenChoreo render production as a canary Rollout, Prometheus analysis with automatic and
  fail-safe rollback, git-recorded releases with imperative promote and abort, read-only
  dashboard and metrics access, and the repeatable canary drill.

### Modified Capabilities

None. No capability specs exist yet; this change depends on `repository-workflow`,
`platform-foundation`, `platform-core`, `policy-guardrails` and `observability` from the
earlier changes, but does not change their requirements.

## Impact

- **New paths**: `just/progressive-delivery.just`; `platform/progressive-delivery/` (Argo
  Rollouts kustomization, analysis, component type, OpenChoreo RBAC, PodMonitor, probe,
  drill); `scripts/<recipe>.sh` wrappers and `scripts/progressive-delivery/`;
  `.github/workflows/rollout-probe.yml`; `releases/`; `tests/progressive-delivery/`;
  `docs/progressive-delivery.md`; one ADR; a NOTICE entry for the OpenChoreo `service` type the
  new type is derived from (Apache-2.0).
- **Versions file**: new keys for the two Argo Rollouts manifest checksums and image digests,
  kustomize 5.8.3, the probe's Go builder and distroless base images, and the published probe
  image. The Argo Rollouts version and plugin checksum (foundation) and promtool
  (observability) are reused, not redefined.
- **Guardrails data**: scan and coverage entries for the probe image.
- **Cluster**: new namespace `argo-rollouts`; five `argoproj.io` CRDs; one
  ClusterComponentType; one ClusterAnalysisTemplate; one ClusterRole and binding for the
  OpenChoreo cluster agent; one PodMonitor; the dashboard's read-only role and ingress policy;
  the persistent drill project `rollout-drill` (4 small pods in production).
- **Depends on**: bootstrap-repository (versions file, tool installer, delegation, sync,
  check conventions), add-platform-foundation (k3d cluster, dedicated kubeconfig, shell
  library, port registry row `rollouts`, tunnels, plugin pin), add-openchoreo-core (OpenChoreo
  v1.3.x with `development`, `staging` and `production`), add-policy-guardrails (constraints
  that cover Deployment and Rollout; production selected by the
  `openchoreo.dev/environment=production` namespace label), add-observability (Prometheus,
  its API policy, the Argo Rollouts ServiceMonitor and dashboard, the canonical scrape-access
  policy, `verify-promql`).
- **Used by**: add-osp-cli, whose `OSP_COMPONENT_TYPE` defaults to `deployment/rollout-service`
  as the golden-path type, and
  add-capstone-demo (runs `drill-canary` and `release-canary` on a template-generated app).
- **Out of scope**: traffic-router-based exact weights (the split follows replica counts),
  blue/green, Argo CD, Rollouts notifications, autoscaling of `rollout-service` components,
  canary-safe mounted config files, upstreaming a Rollout health check to OpenChoreo,
  authentication on the Rollouts dashboard (it is read-only and reachable only through an ssh
  tunnel), and owning the Argo Rollouts ServiceMonitor or Grafana dashboard.
- **Sources**: Argo Rollouts v1.10.2 release, `dashboard-install.yaml` and docs
  (`docs/migrating.md`, workloadRef; `docs/features/analysis.md`; `utils/version/version.go`;
  `go.mod`); OpenChoreo v1.3.3 source (`api/v1alpha1/componenttype_types.go`,
  `internal/validation/component/resource_template.go`,
  `internal/controller/releasebinding/controller_status.go`,
  `internal/networkpolicy/networkpolicy.go`, `internal/pipeline/component/context/`,
  `install/helm/openchoreo-data-plane/templates/cluster-agent/clusterrole.yaml`,
  `samples/getting-started/project.yaml`); k3d-io/k3d#1538 (image import on the containerd
  image store).
