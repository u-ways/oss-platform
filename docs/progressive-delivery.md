# Progressive delivery

Canary releases for production (OpenSpec change `add-progressive-delivery`): Argo Rollouts, an
OpenChoreo component type that renders production as a canary Rollout, Prometheus analysis that
rolls a failing or unmeasurable canary back on its own, production releases recorded in git, and
a repeatable canary drill that proves all of it.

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
| Runtime security | not merged yet: `create-platform` has no `install-falco` step, so `install-progressive-delivery` follows `install-observability`; `add-runtime-security` inserts its re-run before it | bring-up order |
