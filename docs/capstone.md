# Capstone coverage

This project doubles as a platform-engineering capstone. This table maps each capstone item
to the OpenSpec change (or the other repository) that delivers it. IDs are stable and never
reused. Each delivering change adds the proof of its items here; `add-capstone-demo` extends
this document with the end-to-end evidence. There is no status column: whether a change has
landed is recorded by its archive folder and the README roadmap.

| ID | Capstone item | Source | Delivered by | Proof |
| --- | --- | --- | --- | --- |
| AREA-1 | Cluster up with every platform pod healthy, Grafana reachable | M7 area: foundation | `add-platform-foundation`, `add-observability` | Cluster: `just verify-foundation` (every check PASS). Grafana: `just verify-observability` (`grafana-health`, `grafana-login`, `datasource`, `dashboards`, every item PASS) and `just open-grafana` (Grafana 13.3.2 at <http://localhost:3000>) |
| AREA-2 | Gatekeeper blocks a non-compliant workload; Falco watches at runtime | M7 area: security | `add-policy-guardrails`, `add-runtime-security` | Gatekeeper: `just verify-policies` (every example of [`policies/`](../policies/) replayed live, plus the named `deny-*` checks below). Falco: added by `add-runtime-security` |
| AREA-3 | Platform API answers; at least three teams, each with its namespaces | M7 area: platform services | `add-openchoreo-core`, `add-team-tenancy` | API: `just verify-openchoreo api occ` (`/health` answers without a token, the automation client lists namespaces, occ lists projects). Teams: added by `add-team-tenancy`; a team's namespaces show in Prometheus with `just verify-promql teams team=<name>` (`add-observability`) |
| AREA-4 | A team's namespace appears within 30 s of creating the team and goes when the team is deleted | M7 area: automation | `add-team-tenancy` | added by the delivering change |
| AREA-5 | CLI and portal both work; a team is created end to end through the UI | M7 area: user interfaces | `add-osp-cli`, `add-team-tenancy` | added by the delivering change |
| AREA-6 | Portal → API → controllers → Kubernetes connected, with one state shown alike in every interface | M7 area: integration | `add-capstone-demo` | added by the delivering change |
| M8-1 | Argo Rollouts installed with its CRDs | M8 checklist | `add-progressive-delivery` | added by the delivering change |
| M8-2 | API image built, tagged in two versions and pushed to a registry | M8 checklist | `add-capstone-demo`, `u-ways/fastapi-app-template` | added by the delivering change |
| M8-3 | Policy denies a plain Deployment in production | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/): `just verify-policies` `deny-plain-deployment-in-production` (also `deny-replicaset-in-production` and `deny-bare-pod-in-production`) |
| M8-4 | Policy denies a Rollout without a strategy | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/): `just verify-policies` `deny-rollout-without-strategy` (SKIP until `add-progressive-delivery` installs the Rollout CRD, then `--require-rollouts`) |
| M8-5 | Policy allows a Deployment scaled to 0 behind a Rollout `workloadRef`, and leaves other namespaces alone | M8 checklist | `add-policy-guardrails` | [`policies/require-rollout/`](../policies/require-rollout/): `just verify-policies` `allow-replicas-zero-in-production`, `allow-deployment-outside-production`, and `deny-scale-parked-deployment` (the parked Deployment cannot be scaled back up) |
| M8-6 | The API's Rollout is Healthy in production | M8 checklist | `add-progressive-delivery` | added by the delivering change |
| M8-7 | Canary pauses at 25 %, promote completes it, abort returns to stable | M8 checklist | `add-progressive-delivery` | added by the delivering change |
| M8-8 | Rollouts dashboard lists the Rollout as Healthy | M8 checklist | `add-progressive-delivery` | added by the delivering change |
| M8-9 | Grafana shows the production pods and `rollout_info` | M8 checklist | `add-observability` | Production pods: the dashboard Platform / Workload pods (`osp-workload-pods`, environment `production`) and `just verify-promql production`. `rollout_info`: the ServiceMonitor `monitoring/argo-rollouts` (`honorLabels: true`), the Argo Rollouts dashboard (uid `9zNpieqik`) and `just verify-promql rollouts`. Proved offline here with promtool over a synthetic production canary (`just check-observability` `promql-cases`), and live by `add-progressive-delivery`'s drill and `add-capstone-demo`'s `grafana-production-pods` and `rollouts-metrics` checks |
| GRD-1 | Images with critical CVEs denied | M2 guardrail | `add-policy-guardrails` | [`policies/vulnerability-scan/`](../policies/vulnerability-scan/): `just verify-policies` `deny-vulnerable-image-deployment`, `deny-vulnerable-image-rollout` |
| GRD-2 | Missing `commit-sha` or coverage below the bar denied | M2 guardrail | `add-policy-guardrails` | [`policies/code-coverage/`](../policies/code-coverage/): `just verify-policies` `deny-missing-commit-sha-deployment`, `deny-missing-commit-sha-rollout`, `deny-unknown-commit-sha`, and `example:code-coverage/denied-deployment-low-coverage.yaml` |
| GRD-3 | Containers running as root denied at admission | M3 guardrail | `add-policy-guardrails` | [`policies/root-prevention/`](../policies/root-prevention/): `just verify-policies` `deny-root-container-deployment`, `deny-root-container-rollout`, `deny-root-pod` |
| GRD-4 | Falco alerts on a runtime violation | M3 guardrail | `add-runtime-security` | added by the delivering change |
| GAP-1 | CVE and coverage policies also cover `argoproj.io/Rollout` | Beyond the course | `add-policy-guardrails` | Each CVE and coverage denial has a Rollout example: `just verify-policies` `deny-vulnerable-image-rollout`, `deny-missing-commit-sha-rollout`, `example:vulnerability-scan/denied-rollout-unscanned.yaml`, `example:code-coverage/denied-rollout-low-coverage.yaml` and `example:code-coverage/denied-rollout-unknown-sha.yaml`; `just check-policies` rejects a workload constraint that does not match `argoproj.io/Rollout` |
| GAP-2 | A failing canary rolls back on its own (AnalysisTemplate) | Beyond the course | `add-progressive-delivery` | added by the delivering change |
| GAP-3 | Services validate JWTs | Beyond the course | `u-ways/fastapi-app-template` | added by the delivering change |
| GAP-4 | Team reconciliation is level-triggered | Beyond the course | `add-team-tenancy` | added by the delivering change |
| GAP-5 | The platform's own components pass its guardrails | Beyond the course | `add-policy-guardrails` | `just verify-policies` `scope-system-namespace`, `scope-config-safety-net`, `scope-env-labels`, `scope-cells-labelled` and `audit-clean` (zero audit violations across the cluster) |
| RUB-T1 | Components running (15 points) | Rubric: technical | `add-capstone-demo` | added by the delivering change |
| RUB-T2 | Security policies (10) | Rubric: technical | `add-policy-guardrails` | Six Gatekeeper policies in [`policies/`](../policies/): `just check-policies` (gator suites and cross-policy isolation, offline) and `just verify-policies` (live, see [`docs/policy-guardrails.md`](policy-guardrails.md)) |
| RUB-T3 | API and CLI (10) | Rubric: technical | `add-openchoreo-core`, `add-osp-cli` | OpenChoreo API, occ and both MCP servers: `just verify-openchoreo api occ mcp`. `osp`: added by `add-osp-cli` |
| RUB-T4 | Operator, here reconciliation (10) | Rubric: technical | `add-team-tenancy` | added by the delivering change |
| RUB-T5 | UI (5) | Rubric: technical | `add-openchoreo-core` | Portal: `just verify-openchoreo portal identity` and, from the workstation, `just verify-portal-access` (sign-in redirect through the tunnel) |
| RUB-I1 | End-to-end workflow (15) | Rubric: integration | `add-capstone-demo` | added by the delivering change |
| RUB-I2 | Components connected (10) | Rubric: integration | `add-capstone-demo` | added by the delivering change |
| RUB-I3 | State consistent across interfaces (5) | Rubric: integration | `add-capstone-demo` | added by the delivering change |
| RUB-U1 | Explains the architecture (10) | Rubric: understanding | `add-capstone-demo` | added by the delivering change |
| RUB-U2 | Answers questions on design decisions (10) | Rubric: understanding | `add-capstone-demo` | added by the delivering change |

The M8 checklist rows together are the course brief's minimum viable capstone: an API, a new
Gatekeeper policy, and an app released through an Argo Rollout that passes it, verified in
the Rollouts dashboard and in Grafana.
