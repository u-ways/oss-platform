# Capstone coverage

This project doubles as a platform-engineering capstone: an internal developer platform whose
admission policies send production through Argo Rollouts, with an API released as a canary that
passes them, checked in the Rollouts dashboard and in Grafana. This document maps every capstone
item to the code that delivers it and the command and check that prove it. IDs are stable and
never reused. There is no status column: whether a change has landed is recorded by its archive
folder and the README roadmap, and whether the platform holds right now is what `just verify`
prints.

## The 60-second pitch

- **Planes.** OpenChoreo runs the control plane (API, controllers, the Backstage-based portal) and
  the data plane (environments development, staging and production, one cell namespace per team
  and environment) on a single k3d node; ThunderID is the identity provider; the observability
  plane's Prometheus feeds Grafana and the canary analysis.
- **Guardrails.** Gatekeeper admits only scanned, covered, non-root workloads, and in production
  only Argo Rollouts with a canary or blue-green strategy; Falco watches at runtime. The platform's
  own components pass the same policies.
- **Golden path.** `osp app create` makes an app from the template, records its team, registers it
  and puts each commit's image in development; `occ component deploy` promotes to staging;
  `just release-canary` records production in git and starts a canary that aborts on its own when
  its error rate rises.
- **Teams as code.** The linked Teams view and `osp` prepare one declaration for review.
  From publication the controller has 30 s for the namespace, project, access and group,
  and 120 s for three Ready environment cells.
- **Verification.** `just verify` checks the platform and reads existing evidence.
  `just prove-capstone` runs the golden path, controller proof and canary drill.
  The portal and CLI rehearsals run separately.

## How to read the map

Each row names the capstone item (paraphrased from the course brief), where it comes from, the
change or repository that delivers it, the code, the command and check ids that prove it, and what
a passing run shows. Check ids are `<layer>.<check>` from [`verify/layers.toml`](../verify/layers.toml);
`layer:<id>` means every check of a layer. Rows whose proof is end to end (`golden-path-run.*`,
`team-lifecycle.*`, `drill.*`) are proven by `just prove-capstone` and re-reported by `just verify`
while the proof is recent. Run `just verify evidence` in the [team walkthrough](demo-script.md#team-walkthrough)
worktree to check both client recordings. Missing or expired recordings show SKIP.
The presenter checks portal navigation and visual agreement manually.
The map is generated from [`verify/catalogue.toml`](../verify/catalogue.toml)
by `just render-capstone`; `just check` fails when they drift.

## Capstone map

<!-- BEGIN GENERATED: capstone-matrix -->

### Capstone requirements

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| RQ-api | An API that the platform builds, guards and serves | Capstone brief: deliverables | `add-capstone-demo`, `u-ways/fastapi-app-template` | [`verify/capstone.toml`](../verify/capstone.toml), [`scripts/capstone-demo/checks.py`](../scripts/capstone-demo/checks.py) | `just verify capstone`: `capstone.production-endpoint`, `capstone.accepts-platform-token` | `/health` of the demo app in production answers UP with the recorded release's `buildSha`; a platform token is accepted |
| RQ-policy | A new admission policy: production runs Argo Rollouts only | Capstone brief: deliverables | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/) | `just verify policy-guardrails`: `policy-guardrails.deny-plain-deployment-in-production`, `policy-guardrails.deny-rollout-without-strategy`, `policy-guardrails.allow-replicas-zero-in-production` | `production workloads must use an Argo Rollout … To keep the Deployment, set replicas: 0 and reference it from a Rollout via spec.workloadRef.` |
| RQ-app | An app released through an Argo Rollout that passes that policy | Capstone brief: deliverables | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/component-types/rollout-service.yaml`](../platform/progressive-delivery/component-types/rollout-service.yaml), [`releases/`](../releases/) | `just verify capstone`: `capstone.production-rollout`, `golden-path-run.production-canary` | The demo app's production Rollout is Healthy or paused at its first step, with no admission denial since its current ReplicaSet |

### Submission checklist

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| CL-rollouts | Argo Rollouts and its CRDs installed | Capstone brief: checklist | `add-progressive-delivery` | [`platform/progressive-delivery/argo-rollouts/`](../platform/progressive-delivery/argo-rollouts/) | `just verify progressive-delivery`: `progressive-delivery.rollouts-crds`, `progressive-delivery.controller-available` | Five argoproj.io CRDs and an available controller |
| CL-image | The API image built, tagged in two versions and pushed to a registry | Capstone brief: checklist | `add-capstone-demo`, `u-ways/fastapi-app-template` | [`scripts/capstone-demo/golden_path.py`](../scripts/capstone-demo/golden_path.py) | `just verify capstone golden-path`: `capstone.image-tags`, `golden-path.image-published` | At least two commit tags of `ghcr.io/u-ways/<app>`, one per release, and the head commit's tag |
| CL-deploy | The API deployed through the platform, development to staging to production | Capstone brief: checklist | `add-osp-cli`, `add-capstone-demo` | [`cli/`](../cli/), [`scripts/capstone-demo/golden_path.py`](../scripts/capstone-demo/golden_path.py) | `just verify golden-path`: `golden-path.development-current`, `golden-path.promoted`, `golden-path-run.staging` | Development runs the head commit; staging and production bindings exist; production binds the release in `releases/` |
| CL-production | The API's Rollout Healthy in production | Capstone brief: checklist | `add-progressive-delivery`, `add-capstone-demo` | [`releases/`](../releases/) | `just verify capstone progressive-delivery`: `capstone.production-rollout`, `progressive-delivery.production-rollouts-healthy` | Healthy 4/4, or paused at step 1 while a canary waits |
| CL-verify | The release checked in the Argo Rollouts dashboard | Capstone brief: checklist | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/argo-rollouts/`](../platform/progressive-delivery/argo-rollouts/) | `just verify capstone`: `capstone.dashboard-lists-rollout` | The dashboard API lists the Rollout with strategy Canary, Healthy or Paused |
| CL-bonus | Bonus: Argo Rollouts metrics and dashboard in Grafana | Capstone brief: checklist | `add-observability`, `add-capstone-demo` | [`platform/observability/servicemonitor-argo-rollouts.yaml`](../platform/observability/servicemonitor-argo-rollouts.yaml), [`platform/observability/dashboards/`](../platform/observability/dashboards/) | `just verify capstone promql-rollouts`: `capstone.grafana-shows-rollout`, `promql-rollouts.rollout-info-own-namespace` | `rollout_info{strategy="canary"}` for the Rollout, and its running pods equal to its ready replicas |

### Optional extensions

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| OPT-auth | Authentication in front of the API | Capstone brief: optional extensions | `u-ways/fastapi-app-template`, `add-openchoreo-core`, `add-capstone-demo` | [`platform/openchoreo/identity/`](../platform/openchoreo/identity/) | `just verify capstone`: `capstone.rejects-anonymous`, `capstone.rejects-forged-token`, `capstone.accepts-platform-token` | 401 without a token and with a forged one; 200 with a ThunderID client-credentials token |
| OPT-tenancy | Per-team quotas and network isolation | Capstone brief: optional extensions | `add-team-tenancy` | [`teams/`](../teams/), [`platform/team-tenancy/`](../platform/team-tenancy/) | `just verify team-tenancy`: `team-tenancy.cell-quota`, `team-tenancy.cell-limits`, `team-tenancy.cell-netpol` | Every team cell carries the team's quota, limit range and network policies |
| OPT-scanner | Real scanners in the delivery pipeline | Capstone brief: optional extensions | `u-ways/oss-security-workflows`, `u-ways/fastapi-app-template` | [`.github/workflows/security.yml`](../.github/workflows/security.yml) | `just verify golden-path`: `golden-path.ci-green` | The demo app's latest `CI.yml` run on main succeeded, including `Security / Result` Admission still reads the scan data recorded in git (design D8); scanner-fed admission is a next step. |
| OPT-dashboard | Dashboards for the platform | Capstone brief: optional extensions | `add-observability` | [`platform/observability/dashboards/`](../platform/observability/dashboards/) | `just verify observability`: `observability.dashboards`, `observability.dashboard-queries` | Every provisioned dashboard loads and each of its queries returns data |

### Pre-flight

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| PF-cluster | The cluster answers and every platform pod is healthy | Capstone brief: pre-flight | `add-platform-foundation`, `add-capstone-demo` | [`platform/foundation/k3d-config.yaml`](../platform/foundation/k3d-config.yaml) | `just verify platform-foundation capstone`: `platform-foundation.cluster-shape`, `platform-foundation.kubeconfig`, `capstone.platform-pods-ready` | One k3d node, the dedicated kubeconfig, every pod in the platform namespaces Ready |
| PF-policy | Gatekeeper and its constraints are live | Capstone brief: pre-flight | `add-policy-guardrails` | [`platform/gatekeeper/`](../platform/gatekeeper/), [`policies/`](../policies/) | `just verify policy-guardrails`: `policy-guardrails.gatekeeper-ready`, `policy-guardrails.policies-enforced` | Gatekeeper Ready and every constraint enforced |
| PF-api | The platform API answers | Capstone brief: pre-flight | `add-openchoreo-core` | [`platform/openchoreo/control-plane/`](../platform/openchoreo/control-plane/) | `just verify platform-core`: `platform-core.api`, `platform-core.occ` | `/health` without a token; the automation client lists namespaces; occ lists projects |
| PF-dns | Platform host names resolve the same on the server and in the cluster | Capstone brief: pre-flight | `add-platform-foundation` | [`platform/foundation/coredns-custom.yaml`](../platform/foundation/coredns-custom.yaml) | `just verify platform-foundation`: `platform-foundation.hairpin-dns`, `platform-foundation.hairpin` | `*.openchoreo.localhost` resolves in the cluster and the gateway answers from inside |
| PF-idp | The identity provider is ready with generated credentials | Capstone brief: pre-flight | `add-openchoreo-core` | [`platform/openchoreo/identity/`](../platform/openchoreo/identity/) | `just verify platform-core`: `platform-core.identity`, `platform-core.credentials` | ThunderID issues tokens; no published default password works |
| PF-origins | Sign-in works from the workstation's own URLs | Capstone brief: pre-flight | `add-openchoreo-core`, `add-platform-foundation` | [`platform/foundation/ports.tsv`](../platform/foundation/ports.tsv) | `just verify platform-core access`: `platform-core.portal`, `layer:access` | The portal redirects to ThunderID on the same host name and port the tunnel uses |

### Minimum viable capstone

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| MVC-api | An API | Capstone brief: minimum viable capstone | `add-capstone-demo`, `u-ways/fastapi-app-template` | [`scripts/capstone-demo/checks.py`](../scripts/capstone-demo/checks.py) | `just verify capstone`: `capstone.production-endpoint` | UP with the recorded release's build SHA |
| MVC-policy | A new admission policy | Capstone brief: minimum viable capstone | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/) | `just verify policy-guardrails`: `policy-guardrails.deny-plain-deployment-in-production`, `policy-guardrails.deny-rollout-without-strategy` | Both denials, each with its fix in the message |
| MVC-rollout | An app released through an Argo Rollout that passes it | Capstone brief: minimum viable capstone | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/component-types/rollout-service.yaml`](../platform/progressive-delivery/component-types/rollout-service.yaml) | `just verify capstone`: `capstone.production-rollout`, `drill.promote-completes` | Healthy production Rollout; the drill promotes a canary to Healthy |
| MVC-verify | Checked in the Rollouts dashboard and in Grafana | Capstone brief: minimum viable capstone | `add-progressive-delivery`, `add-observability`, `add-capstone-demo` | [`platform/observability/servicemonitor-argo-rollouts.yaml`](../platform/observability/servicemonitor-argo-rollouts.yaml) | `just verify capstone`: `capstone.dashboard-lists-rollout`, `capstone.grafana-shows-rollout` | The dashboard lists it; Grafana shows its pods and `rollout_info` |

### Requirement areas

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| AREA-1 | Cluster up with every platform pod healthy, Grafana reachable | M7 area: foundation | `add-platform-foundation`, `add-observability`, `add-capstone-demo` | [`platform/foundation/`](../platform/foundation/), [`platform/observability/`](../platform/observability/) | `just verify platform-foundation observability capstone`: `platform-foundation.cluster-shape`, `capstone.platform-pods-ready`, `observability.grafana-health`, `observability.grafana-login` | Every check PASS; Grafana 13.3.2 answers at <http://localhost:3000> through `just open-grafana` |
| AREA-2 | Gatekeeper blocks a non-compliant workload; Falco watches at runtime | M7 area: security | `add-policy-guardrails`, `add-runtime-security` | [`policies/`](../policies/), [`platform/runtime-security/`](../platform/runtime-security/) | `just verify policy-guardrails runtime-security`: `policy-guardrails.deny-vulnerable-image-deployment`, `runtime-security.detect-shell-and-root` | The vulnerable image is denied; a root shell raises the Falco alerts |
| AREA-3 | Platform API answers; at least three teams, each with its namespaces | M7 area: platform services | `add-openchoreo-core`, `add-team-tenancy` | [`teams/`](../teams/), [`platform/team-tenancy/`](../platform/team-tenancy/) | `just verify platform-core team-tenancy`: `platform-core.api`, `team-tenancy.teams-in-sync`, `team-tenancy.cells-ready` | `team-platform`, `team-payments` and `team-catalogue`, each with three Ready cells |
| AREA-4 | The controller provisions and removes a team after publication | M7 area: automation | `add-team-tenancy` | [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/) | `just prove-capstone`: `team-lifecycle.team-appears-30s`, `team-lifecycle.team-disappears-30s` | The namespace, project, access binding and group appear within 30 s of publication. Within 30 s of publishing the removal, the binding and group are gone and namespace deletion has started. The [controller proof](team-tenancy.md#recorded-timings) on 2 December 2026 measured 10.5 s to start deletion and 31 s to NotFound, both from publication. |
| AREA-5 | Create, list and delete an empty team through the portal and the CLI | M7 area: user interfaces | `add-osp-cli`, `add-team-tenancy`, `add-capstone-demo`, `add-team-lifecycle-interfaces` | [`cli/`](../cli/), [`scripts/team-tenancy/view/`](../scripts/team-tenancy/view/), [`scripts/capstone-demo/team_demo.py`](../scripts/capstone-demo/team_demo.py) | `just verify osp-cli golden-path evidence`: `layer:osp-cli`, `golden-path.teams-consistent`, `evidence.teams-portal`, `evidence.teams-cli`, `evidence.teams-browser` | Both clients reach Ready and verified cleanup on the same lab target, in separate sessions with distinct namespace UIDs. The presenter checks the signed-in portal link and matching rows. |
| AREA-6 | One team across the portal, API, controller, Kubernetes and CLI | M7 area: integration | `add-capstone-demo`, `add-team-lifecycle-interfaces` | [`scripts/team-tenancy/`](../scripts/team-tenancy/), [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/), [`scripts/capstone-demo/team_demo.py`](../scripts/capstone-demo/team_demo.py) | `just verify golden-path team-tenancy evidence`: `golden-path.registered`, `golden-path.owner-consistent`, `team-tenancy.teams-in-sync`, `evidence.teams-portal`, `evidence.teams-browser` | One file, a fresh controller pass for each publication, the labelled namespace and three Ready cells, then the original hash and identities after removal |

### Rubric

| ID | Capstone item | Points | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- | --- |
| RUB-T1 | Components running | 15 | Rubric: technical | `add-capstone-demo` | [`verify/layers.toml`](../verify/layers.toml) | `just verify`: `platform-foundation.cluster-shape`, `capstone.platform-pods-ready`, `platform-core.pods`, `policy-guardrails.gatekeeper-ready`, `runtime-security.falco-ready`, `observability.workloads-ready`, `progressive-delivery.controller-available`, `team-tenancy.controller-ready` | Every component's readiness check PASS |
| RUB-T2 | Security policies | 10 | Rubric: technical | `add-policy-guardrails`, `add-runtime-security` | [`policies/`](../policies/) | `just verify policy-guardrails runtime-security`: `policy-guardrails.deny-vulnerable-image-deployment`, `policy-guardrails.deny-missing-commit-sha-deployment`, `policy-guardrails.deny-root-container-deployment`, `policy-guardrails.deny-plain-deployment-in-production`, `policy-guardrails.deny-rollout-without-strategy`, `policy-guardrails.audit-clean`, `runtime-security.detect-shell-and-root` | Each denial with its message; zero audit violations; the Falco alerts |
| RUB-T3 | API and CLI | 10 | Rubric: technical | `add-openchoreo-core`, `add-osp-cli` | [`cli/`](../cli/) | `just verify platform-core osp-cli`: `platform-core.api`, `platform-core.occ`, `layer:osp-cli`, `golden-path-run.create` | API and occ answer; osp doctor ok; osp app create took a new app to development |
| RUB-T4 | Operator (reconciliation) | 10 | Rubric: technical | `add-team-tenancy` | [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/) | `just verify team-tenancy evidence`: `team-tenancy.controller-ready`, `team-tenancy.teams-in-sync`, `team-lifecycle.drift-repaired` | The controller is Ready, teams are in sync and a recent proof shows drift repaired within 30 s |
| RUB-T5 | User interface | 5 | Rubric: technical | `add-openchoreo-core`, `add-observability`, `add-progressive-delivery` | [`platform/foundation/ports.tsv`](../platform/foundation/ports.tsv) | `just verify platform-core observability capstone`: `platform-core.portal`, `platform-core.identity`, `observability.grafana-login`, `capstone.dashboard-lists-rollout` | Portal sign-in, Grafana login and the Rollouts dashboard answer |
| RUB-I1 | End-to-end workflow | 15 | Rubric: integration | `add-capstone-demo` | [`scripts/capstone-demo/golden_path.py`](../scripts/capstone-demo/golden_path.py), [`scripts/capstone-demo/canary_drill.py`](../scripts/capstone-demo/canary_drill.py) | `just prove-capstone`: `golden-path-run.production-canary`, `team-lifecycle.team-appears-30s`, `team-lifecycle.team-disappears-30s`, `drill.split-measured`, `drill.promote-completes`, `drill.abort-returns-to-stable`, `drill.auto-abort-on-errors` | A new app reaches a production canary; a team appears and goes; the canary drill passes |
| RUB-I2 | Components connected | 10 | Rubric: integration | `add-capstone-demo` | [`platform/progressive-delivery/analysis/success-rate.yaml`](../platform/progressive-delivery/analysis/success-rate.yaml), [`platform/progressive-delivery/monitoring/podmonitor.yaml`](../platform/progressive-delivery/monitoring/podmonitor.yaml) | `just verify golden-path capstone`: `golden-path.development-current`, `capstone.analysis-wiring`, `capstone.app-request-series`, `capstone.dashboard-lists-rollout`, `capstone.grafana-shows-rollout` | CI image in development; analysis on the only Prometheus; request series with the pod-template hash |
| RUB-I3 | State consistent across interfaces | 5 | Rubric: integration | `add-capstone-demo`, `add-team-tenancy`, `resolve-portal-team-owners` | [`scripts/capstone-demo/checks.py`](../scripts/capstone-demo/checks.py), [`scripts/team-tenancy/verify_teams.py`](../scripts/team-tenancy/verify_teams.py) | `just verify golden-path team-tenancy`: `golden-path.owner-consistent`, `golden-path.teams-consistent`, `team-tenancy.teams-in-sync`, `team-tenancy.portal-groups` | The repository, OpenChoreo and `osp app list` agree on the owner. Published teams and namespaces match `osp team list`. Every team owner link resolves in the portal catalogue. |
| RUB-U1 | Explains the architecture | 10 | Rubric: understanding | `add-capstone-demo` | [`docs/masterplan.drawio`](../docs/masterplan.drawio), [`docs/capstone.md`](../docs/capstone.md) | `just verify docs`: `docs.matrix-current`, `docs.masterplan-current`, `docs.adr-present` (presenter-judged) | The presenter walks the as-built masterplan and the capstone map |
| RUB-U2 | Answers questions on design decisions | 10 | Rubric: understanding | `add-capstone-demo` | [`docs/retrospective.md`](../docs/retrospective.md), [`docs/adr/`](../docs/adr/) | `just verify docs`: `docs.retrospective-evidence`, `docs.demo-script-consistent` (presenter-judged) | The presenter answers from the ADRs and the retrospective |

### Success checklist (module 8)

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| M8-1 | Argo Rollouts installed with its CRDs | M8 checklist | `add-progressive-delivery` | [`platform/progressive-delivery/argo-rollouts/`](../platform/progressive-delivery/argo-rollouts/) | `just verify progressive-delivery`: `progressive-delivery.rollouts-crds`, `progressive-delivery.controller-available`, `progressive-delivery.dashboard-available`, `progressive-delivery.plugin-version` | Every row PASS |
| M8-2 | API image built, tagged in two versions and pushed to a registry | M8 checklist | `add-capstone-demo`, `u-ways/fastapi-app-template` | [`scripts/capstone-demo/golden_path.py`](../scripts/capstone-demo/golden_path.py) | `just verify capstone golden-path`: `capstone.image-tags`, `golden-path.image-published` | Two or more commit tags (and the `.project-version` tags) of the demo app on GHCR |
| M8-3 | Policy denies a plain Deployment in production | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/) | `just verify policy-guardrails`: `policy-guardrails.deny-plain-deployment-in-production`, `policy-guardrails.deny-replicaset-in-production`, `policy-guardrails.deny-bare-pod-in-production` | `Deployment guardrails-test-production/api is not allowed: production workloads must use an Argo Rollout …` |
| M8-4 | Policy denies a Rollout without a strategy | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/) | `just verify policy-guardrails`: `policy-guardrails.deny-rollout-without-strategy` | `Rollout guardrails-test-production/api must define spec.strategy.canary or spec.strategy.blueGreen.` |
| M8-5 | Policy allows a Deployment scaled to 0 behind a Rollout `workloadRef`, and leaves other namespaces alone | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/) | `just verify policy-guardrails`: `policy-guardrails.allow-replicas-zero-in-production`, `policy-guardrails.allow-deployment-outside-production`, `policy-guardrails.deny-scale-parked-deployment` | Admitted, admitted, and the parked Deployment cannot be scaled back up |
| M8-6 | The API's Rollout is Healthy in production | M8 checklist | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/component-types/rollout-service.yaml`](../platform/progressive-delivery/component-types/rollout-service.yaml), [`releases/`](../releases/) | `just verify capstone progressive-delivery`: `capstone.production-rollout`, `progressive-delivery.production-rollouts-healthy` | Healthy 4/4 under every guardrail |
| M8-7 | Canary pauses at 25 %, promote completes it, abort returns to stable | M8 checklist | `add-progressive-delivery`, `add-capstone-demo` | [`scripts/capstone-demo/canary_drill.py`](../scripts/capstone-demo/canary_drill.py) | `just drill-capstone`: `drill.pause-at-first-step`, `drill.split-measured`, `drill.promote-completes`, `drill.abort-returns-to-stable` | 10–40 % of 200 new-connection requests on the canary; Healthy after promote; all stable after abort |
| M8-8 | Rollouts dashboard lists the Rollout as Healthy | M8 checklist | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/argo-rollouts/`](../platform/progressive-delivery/argo-rollouts/) | `just verify capstone progressive-delivery`: `capstone.dashboard-lists-rollout`, `progressive-delivery.dashboard-api` | Healthy, strategy Canary; `just open-rollouts` opens it at <http://localhost:3100/rollouts> |
| M8-9 | Grafana shows the production pods and `rollout_info` | M8 checklist | `add-observability`, `add-capstone-demo` | [`platform/observability/servicemonitor-argo-rollouts.yaml`](../platform/observability/servicemonitor-argo-rollouts.yaml), [`platform/observability/promql-checks.yaml`](../platform/observability/promql-checks.yaml) | `just verify capstone promql-production promql-rollouts`: `capstone.grafana-shows-rollout`, `promql-production.production-pods-running`, `promql-rollouts.rollout-info-own-namespace` | Running pods equal ready replicas; one `rollout_info` series with `strategy="canary"` |

### Module 2 and 3 guardrails

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| GRD-1 | Images with critical CVEs denied | M2 guardrail | `add-policy-guardrails` | [`policies/vulnerability-scan/`](../policies/vulnerability-scan/) | `just verify policy-guardrails`: `policy-guardrails.deny-vulnerable-image-deployment`, `policy-guardrails.deny-vulnerable-image-rollout` | `Image httpd:2.4 has 2 critical CVEs, exceeding maximum allowed (0)` |
| GRD-2 | Missing `commit-sha` or coverage below the bar denied | M2 guardrail | `add-policy-guardrails` | [`policies/code-coverage/`](../policies/code-coverage/) | `just verify policy-guardrails`: `policy-guardrails.deny-missing-commit-sha-deployment`, `policy-guardrails.deny-missing-commit-sha-rollout`, `policy-guardrails.deny-unknown-commit-sha` | `Missing required annotation: commit-sha`; `No coverage data found for commit …` |
| GRD-3 | Containers running as root denied at admission | M3 guardrail | `add-policy-guardrails` | [`policies/root-prevention/`](../policies/root-prevention/) | `just verify policy-guardrails`: `policy-guardrails.deny-root-container-deployment`, `policy-guardrails.deny-root-container-rollout`, `policy-guardrails.deny-root-pod` | `Container app is configured to run as root (UID: 0)` |
| GRD-4 | Falco alerts on a runtime violation | M3 guardrail | `add-runtime-security` | [`platform/runtime-security/falco/`](../platform/runtime-security/falco/) | `just verify runtime-security`: `runtime-security.detect-shell-and-root`, `runtime-security.sidekick-counted` | `Interactive shell in workload container` and `Root process in workload container` for one PID |

### Expected outputs

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| OUT-vulnerable | Gatekeeper blocks a vulnerable deployment | M8 expected outputs | `add-policy-guardrails` | [`policies/vulnerability-scan/`](../policies/vulnerability-scan/) | `just run-demo denials`: `policy-guardrails.deny-vulnerable-image-deployment` | The `httpd:2.4` Deployment denied: 2 critical and 4 high CVEs |
| OUT-falco | Falco logs a runtime violation | M8 expected outputs | `add-runtime-security` | [`platform/runtime-security/falco/`](../platform/runtime-security/falco/) | `just run-demo falco`: `runtime-security.detect-shell-and-root` | The shell and root alerts for the demo pod |
| OUT-api | The Teams API returns published teams and observed status | M8 expected outputs | `add-openchoreo-core`, `add-team-tenancy`, `add-team-lifecycle-interfaces` | [`scripts/team-tenancy/`](../scripts/team-tenancy/), [`scripts/capstone-demo/team_demo.py`](../scripts/capstone-demo/team_demo.py) | `just verify platform-core team-tenancy evidence`: `platform-core.api`, `team-tenancy.teams-in-sync`, `evidence.teams-portal`, `evidence.teams-cli` | Authenticated `GET /api/teams` through `osp team list --live --format json` shows the namespace, access, group and cells, then their absence |
| OUT-cli | The CLI creates, lists and deletes teams and creates apps | M8 expected outputs | `add-osp-cli`, `add-team-tenancy`, `add-team-lifecycle-interfaces` | [`cli/`](../cli/), [`scripts/capstone-demo/team_demo.py`](../scripts/capstone-demo/team_demo.py) | `just verify golden-path evidence`: `golden-path.teams-consistent`, `golden-path-run.create`, `evidence.teams-cli` | `just run-demo teams cli` records both writes from osp, live status and full cleanup. The offline list still matches OpenChoreo. |
| OUT-automation | The operator creates and removes team namespaces on its own | M8 expected outputs | `add-team-tenancy` | [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/) | `just prove-capstone`: `team-lifecycle.team-appears-30s`, `team-lifecycle.team-disappears-30s`, `team-lifecycle.drift-repaired` | Namespace creation, drift repair and the start of deletion each take at most 30 s. The proof allows another 180 s for namespace NotFound and reports that time separately. |
| OUT-ui | Open Teams from the portal, manage a team and see the app owner | M8 expected outputs | `add-openchoreo-core`, `add-capstone-demo`, `add-team-lifecycle-interfaces` | [`platform/openchoreo/control-plane/`](../platform/openchoreo/control-plane/), [`scripts/team-tenancy/view/`](../scripts/team-tenancy/view/), [`docs/demo-script.md`](../docs/demo-script.md) | `just verify golden-path platform-core evidence`: `golden-path.portal-shows-app`, `platform-core.portal`, `evidence.teams-portal`, `evidence.teams-browser` | The presenter follows the Teams link, submits both changes, checks the live table and returns to the catalogue to show owner team-payments. |

### Modules

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| MOD-M1 | Foundations: a reproducible cluster reached only over ssh | Module 1 | `bootstrap-repository`, `add-platform-foundation` | [`platform/foundation/`](../platform/foundation/), [`scripts/on-server.sh`](../scripts/on-server.sh) | `just verify platform-foundation access`: `platform-foundation.cluster-shape`, `platform-foundation.loopback-ports`, `layer:access` | One node, loopback-only ports, tunnels that work |
| MOD-M2 | Policy as code: compliance checked on every change | Module 2 | `add-policy-guardrails` | [`policies/`](../policies/) | `just verify policy-guardrails`: `policy-guardrails.deny-vulnerable-image-deployment`, `policy-guardrails.deny-missing-commit-sha-deployment` | Both denials with their messages |
| MOD-M3 | Runtime security | Module 3 | `add-runtime-security` | [`platform/runtime-security/`](../platform/runtime-security/) | `just verify runtime-security`: `runtime-security.detect-shell-and-root`, `runtime-security.noise-budget` | Alerts for a shell, and a quiet platform otherwise |
| MOD-M4 | A developer-facing platform API | Module 4 | `add-openchoreo-core` | [`platform/openchoreo/`](../platform/openchoreo/) | `just verify platform-core`: `platform-core.api`, `platform-core.mcp` | The OpenChoreo API and its MCP servers answer |
| MOD-M5 | A CLI for platform operations | Module 5 | `add-osp-cli` | [`cli/`](../cli/) | `just verify osp-cli`: `layer:osp-cli`, `golden-path-run.create` | osp doctor ok; osp app create ran end to end |
| MOD-M6 | Platform automation with an operator | Module 6 | `add-team-tenancy` | [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/) | `just prove-capstone`: `team-tenancy.controller-ready`, `team-lifecycle.drift-repaired`, `team-lifecycle.source-outage-stop` | Drift repaired; nothing removed when the source is unusable |
| MOD-M7 | A full-stack platform experience: portal, identity and dashboards | Module 7 | `add-openchoreo-core`, `add-observability` | [`platform/openchoreo/identity/`](../platform/openchoreo/identity/), [`platform/observability/dashboards/`](../platform/observability/dashboards/) | `just verify platform-core observability`: `platform-core.portal`, `platform-core.identity`, `observability.dashboards` | Portal sign-in through ThunderID; Grafana dashboards |
| MOD-M8 | Progressive delivery and the capstone demo | Module 8 | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/`](../platform/progressive-delivery/), [`docs/demo-script.md`](../docs/demo-script.md) | `just prove-capstone`: `capstone.production-rollout`, `drill.auto-abort-on-errors` | A canary that promotes, aborts by hand and aborts on its own |

### Closed gaps

| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |
| --- | --- | --- | --- | --- | --- | --- |
| GAP-1 | CVE and coverage policies also cover `argoproj.io/Rollout` | Beyond the course | `add-policy-guardrails` | [`policies/vulnerability-scan/`](../policies/vulnerability-scan/), [`policies/code-coverage/`](../policies/code-coverage/) | `just verify policy-guardrails`: `policy-guardrails.deny-vulnerable-image-rollout`, `policy-guardrails.deny-missing-commit-sha-rollout` | Rollout denials, plus the Rollout examples of `policies/` replayed live |
| GAP-2 | A failing canary rolls back on its own (AnalysisTemplate) | Beyond the course | `add-progressive-delivery`, `add-capstone-demo` | [`platform/progressive-delivery/analysis/success-rate.yaml`](../platform/progressive-delivery/analysis/success-rate.yaml) | `just drill-capstone`: `drill.auto-abort-on-errors`, `capstone.analysis-wiring`, `capstone.app-request-series` | The AnalysisRun fails and the Rollout aborts with no abort command, within 5 minutes |
| GAP-3 | Services validate JWTs | Beyond the course | `u-ways/fastapi-app-template`, `add-capstone-demo` | [`scripts/capstone-demo/checks.py`](../scripts/capstone-demo/checks.py) | `just verify capstone`: `capstone.rejects-anonymous`, `capstone.rejects-forged-token`, `capstone.accepts-platform-token` | 401, 401, 200 |
| GAP-4 | Team reconciliation is level-triggered | Beyond the course | `add-team-tenancy` | [`platform/team-tenancy/controller/`](../platform/team-tenancy/controller/) | `just prove-capstone`: `team-lifecycle.drift-repaired`, `team-lifecycle.binding-tamper-reverted`, `team-lifecycle.source-outage-stop` | A deleted namespace, a stripped label and a removed member repaired within 30 s |
| GAP-5 | The platform's own components pass its guardrails | Beyond the course | `add-policy-guardrails`, `add-runtime-security` | [`policies/`](../policies/) | `just verify policy-guardrails runtime-security`: `policy-guardrails.scope-system-namespace`, `policy-guardrails.audit-clean`, `runtime-security.guardrails-admit` | Zero audit violations across the cluster |

<!-- END GENERATED: capstone-matrix -->

## Deviations

- **Team lifecycle.** The portal links to a paired workstation view. It shares the Teams API
  with `osp`. A normal change awaits review of one file. The timed run needs the
  [ADR 017](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md) exception and
  an authorised lab. The [live preview](team-tenancy.md#live-preview) confirmed
  signed-in navigation, matching team lists and matching create previews. Both clients
  still need a live run from submission to verified cleanup. Historical controller
  timings cover the independent tenancy suite.
  The portal imports [team owner names](team-tenancy.md#portal-team-owners) from managed
  namespaces. ThunderID supplies membership and `team-tenancy.portal-groups` checks catalogue links.
- **Course vocabulary.** The team operator is the teams controller working with OpenChoreo.
  ThunderID supplies identity and GHCR serves images anonymously.
- **Demo app identity.** ThunderID issues client-credentials tokens with the client id as their
  audience, so the demo app's release bindings carry an `OIDC_AUDIENCE` override (design D15 of
  `add-capstone-demo`); the Workload keeps the app's own audience.

## Links

- Latest evidence: `docs/evidence/capstone-proof.md`, written by `just record-evidence` from the
  newest complete, passing `just prove-capstone` run.
- Operator guide: [`docs/capstone-demo.md`](capstone-demo.md); demo script:
  [`docs/demo-script.md`](demo-script.md); retrospective: [`docs/retrospective.md`](retrospective.md).
- Masterplan: [`docs/masterplan.drawio`](masterplan.drawio), exported to
  [page 1](masterplan-1-golden-path.png), [page 2](masterplan-2-platform-by-plane.png),
  [page 3](masterplan-3-build-roadmap.png) and [page 4](masterplan-4-capstone-proof.png).
