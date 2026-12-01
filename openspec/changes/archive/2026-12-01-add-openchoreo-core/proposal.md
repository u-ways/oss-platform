# Proposal: add the OpenChoreo core

## Why

The foundation gives us an empty, loopback-only k3d cluster. The platform still has no core: nothing
turns "run this image in development, then promote it" into running workloads, and there is no
portal, platform API, identity provider or audit trail. OpenChoreo v1.3 provides all of that
(control, data and observability planes, a Backstage-based portal and ThunderID), but its k3d quick
start is a laptop demo that we cannot adopt as it is:

- It pipes an install script from GitHub into bash and reads values files and manifests from raw
  GitHub URLs at install time, so what runs is not what we reviewed.
- It ships published credentials: console users with `Admin@123`, `Dev@123`, `PE@123` and
  `SRE@123`, the OpenSearch admin password `ThisIsTheOpenSearchPassword1`, an OpenBao root token
  of `root`, a fixed Backstage session secret and nine fixed OAuth client secrets.
- Two images float (`latest-dev` for the `occ remote` agent, and a `busybox:latest` init container
  in the OpenSearch chart), and sample OAuth applications and secrets are seeded that a platform
  should not carry.
- It serves the console on port 8080, which is reserved on our workstation, and it lets pods reach
  the gateways through `host.k3d.internal`, which stops working once the foundation binds every
  port to `127.0.0.1`.

We need the same planes installed as reviewed, pinned code, with our own credentials, reachable over
ssh tunnels, and with the facts that later layers depend on (namespaces, labels, API and identity
endpoints, the bring-up recipe) written down and verified.

## What Changes

- **OpenChoreo v1.3.3 as code.** `just install-openchoreo [phases...]` installs, in order and
  idempotently: Gateway API CRDs v1.5.1 (sha256-checked), cert-manager v1.19.4, External Secrets
  Operator 2.0.1, kgateway v2.3.11 (the version OpenChoreo's v1.3 docs require for Kubernetes 1.37),
  OpenBao (chart 0.25.6) with the `default` ClusterSecretStore, ThunderID (chart 1.0.1), the control
  plane (API, controllers, Backstage portal), the data plane, and the observability plane core with
  the OpenSearch logs module 0.7.0, the OpenSearch tracing module 0.8.0 and the Kubernetes events
  collector 0.1.2. Every values file is ours, in `platform/openchoreo/`; every pin and chart archive
  checksum is in `versions.env`; helm is the foundation's pinned 4.3.2; no script or values file is
  fetched at runtime.
- **Platform bring-up.** `just create-platform` creates the cluster and installs OpenChoreo; later
  layers extend this one recipe.
- **No workflow plane.** Applications build in GitHub Actions and reach the cluster as GHCR images,
  so the platform skips Argo Workflows, the in-cluster registry and its insecure mirror, and turns
  the portal's build features off. An ADR records why. This deviates from the project's original
  four-plane decision and needs the owner's confirmation.
- **No metrics module here.** `add-observability` owns OpenChoreo's Prometheus module as the
  platform's only Prometheus; this change installs only the observability plane core and the
  OpenSearch modules.
- **Generated credentials.** One generated Secret, `openchoreo-credentials` in
  `oss-platform-system`, is the source of every password, client secret and token, including the
  ThunderID console admin; each consumer gets a derived Secret. Every published default above is
  replaced, ThunderID's bootstrap reads the values through environment placeholders, and an ADR
  records why platform credentials stay out of OpenBao.
- **Workload secret store.** OpenBao in dev mode backs the `default` ClusterSecretStore for
  workload secrets only: no seeded samples, the writer role bound to one ServiceAccount, and the
  root token revoked once OpenBao is configured. A live check round-trips a throwaway secret.
- **Trimmed identity bootstrap.** Four console users with generated passwords and self-registration
  off; OAuth applications only for the portal, `occ`, MCP clients, the observer, the ThunderID
  system application and a new `oss-platform-automation` client (client credentials, bound to the
  `admin` role) for server-side automation. The upstream sample applications are not created.
- **Same URLs everywhere.** Console, API and ThunderID on `*.openchoreo.localhost:8180`, the
  observer on `observer.openchoreo.localhost:11080`, applications on
  `<env>-<namespace>.openchoreoapis.localhost:19080`. The ports are the foundation's registry rows,
  bound to `127.0.0.1`; `just open-portal` forwards all three from the workstation, so OAuth
  redirect URIs and issuers match on both machines, and the foundation's hairpin lets pods use the
  same URLs. `just verify-portal-access` proves the sign-in redirect through the tunnel.
- **Default resources.** In the control-plane namespace `default`: Environments `development`,
  `staging` and `production`, DeploymentPipeline `default` (development → staging → production),
  Project `default` with one ProjectReleaseBinding per environment, and Project `smoke`. OpenChoreo's
  ClusterProjectType, four ClusterComponentTypes and five ClusterTraits are vendored byte-for-byte
  from v1.3.3 with recorded checksums and attributed in `NOTICE`.
- **CLI and MCP access.** `just login-occ` installs the pinned `occ` on the workstation and starts
  the PKCE login; server-side automation logs in with client credentials. The control-plane and
  observability MCP servers are documented and verified with `tools/list`; `just show-mcp-token`
  prints a one-hour admin token for MCP clients that cannot sign in over plain HTTP.
- **Namespace and label contract.** `platform/openchoreo/namespaces.yaml` records the system
  namespaces and how environment namespaces are named and labelled
  (`dp-<namespace>-<project>-<environment>-<hash>`, `openchoreo.dev/environment=<env>`), which the
  guardrails, runtime security and observability layers select on, with a shared helper that both
  this layer and the guardrails use to find stray labels. Verification proves it live.
- **Verification.** `just verify-openchoreo [checks...]` prints PASS or FAIL per check, including a
  smoke test that deploys `ghcr.io/stefanprodan/podinfo:6.17.0` (pinned by digest) through
  OpenChoreo to `development` and calls it through the data-plane gateway. `just check-openchoreo`
  (part of `just check`) renders every release with the pinned helm and checks the output; it needs
  the network only to fill its chart cache.
- **Spikes first**, then two ADRs, `docs/platform-core.md` and an updated masterplan.

## Capabilities

### New Capabilities

- `platform-core`: the OpenChoreo installation that every developer-facing layer builds on: pinned
  planes and prerequisites, generated credentials, the workload secret store, the identity
  bootstrap, default platform resources, workstation and in-cluster access to the portal, API,
  observer and applications, `occ` and MCP access, the namespace and label contract, the platform
  bring-up recipe and the layer's health verification.

### Modified Capabilities

None. This change consumes `repository-workflow` (justfile,
`versions.env`, delegation, `just check`) and `platform-foundation` (cluster, port registry,
hairpin, tunnels, tool install, helm and occ pins, secret strength rule) without changing their
requirements.

## Impact

- **New files:** `platform/openchoreo/` (values, manifests, vendored upstream resources and their
  checksums, the namespace contract), `scripts/openchoreo/` (one script per recipe, plus the
  credentials tool, render and render checks), `tests/openchoreo/*.bats` and
  `tests/fixtures/openchoreo/`, `just/openchoreo.just`, `docs/platform-core.md`, two ADRs, and
  `NOTICE` and `LICENSES/Apache-2.0.txt` if they do not exist yet.
- **Edited files:** `versions.env` (OpenChoreo block; `helm` added to `TOOLS_CHECK`, bootstrap's pinned `yq` to
  `TOOLS_SERVER`),
  `platform/foundation/ports.tsv` (the `check` URLs of the `openchoreo` and `observer` rows),
  `scripts/lib/kube.sh` (`stray_environment_namespaces`) and `tests/lib/kube.bats`, `.yamllint.yaml`
(the vendored files stay byte-identical), the CI workflow (a chart cache step),
  `docs/access.md` (regenerated table), the Proof cells of `docs/capstone.md` rows `AREA-3`,
  `RUB-T3` and `RUB-T5`, `README.md` layout,
  `docs/masterplan.drawio` page 2 and its PNG, and the `openspec/config.yaml` context.
- **Cluster objects:** namespaces `cert-manager`, `external-secrets`, `openbao`, `thunder`,
  `openchoreo-control-plane`, `openchoreo-data-plane`, `openchoreo-observability-plane` and
  `oss-platform-system`, plus OpenChoreo's generated `dp-*` namespaces; the label
  `openchoreo.dev/control-plane=true` on `default`.
- **Footprint:** about 4 GiB of working memory is expected; verification fails above 6 GiB for this
  layer's pods. The server has 27 GiB.
- **Contracts for later changes:** `just create-platform` is the bring-up; environment namespaces
  are selected by `openchoreo.dev/environment`, and verification namespaces labelled
  `oss-platform.dev/verify` are exempt; the ThunderID system client and the automation client are
  derived from `oss-platform-system/openchoreo-credentials`; a new Project needs one
  ProjectReleaseBinding per environment; the API is `http://api.openchoreo.localhost:8180` with an
  unauthenticated `/health`; the observability plane namespace carries no environment label and
  keeps the chart's NetworkPolicy; `add-observability` installs the metrics module; nobody outside
  the platform reads namespace `openbao`.

### Out of scope

- The workflow plane, OpenChoreo's metrics module, Grafana and dashboards.
- TLS on the gateways, an external identity provider, high availability, multi-cluster planes,
  persistent OpenBao storage and replacing OpenSearch's demo TLS material.
- OpenChoreo's AI agents (RCA, FinOps, portal assistant) and `occ remote` dependency tunnelling.
- Custom ComponentTypes (the Rollout-emitting type belongs to `add-progressive-delivery`) and team
  tenancy (`add-team-tenancy`).
- Admission policies and runtime detection, which select on the contract recorded here.
- The aggregate `just verify`, which `add-capstone-demo` builds.

### Sources

- OpenChoreo v1.3 k3d guide and installation guide:
  <https://openchoreo.dev/docs/getting-started/try-it-out/on-k3d-locally/>,
  <https://openchoreo.dev/docs/getting-started/try-it-out/on-your-environment/>
- OpenChoreo v1.3.3 release, install assets, samples and API definition:
  <https://github.com/openchoreo/openchoreo/releases/tag/v1.3.3>,
  <https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d>,
  <https://github.com/openchoreo/openchoreo/tree/v1.3.3/samples/getting-started>,
  <https://github.com/openchoreo/openchoreo/blob/v1.3.3/openapi/openchoreo-api.yaml>
- OpenChoreo MCP servers, CLI installation and configuration:
  <https://openchoreo.dev/docs/reference/mcp-servers/>,
  <https://openchoreo.dev/docs/getting-started/cli-installation/>,
  <https://openchoreo.dev/docs/platform-engineer-guide/cli-configuration/>
- ThunderID 1.0.1 Helm chart (setup job, `setup.secretEnv`, `setup.admin.passwordRef`, bootstrap
  placeholders): <https://github.com/thunder-id/thunderid/tree/v1.0.1/install/helm>
- OpenChoreo community observability modules:
  <https://github.com/openchoreo/community-modules>
- OpenSearch Helm chart 3.3.0 (`persistence.enableInitChown`, `securityConfig`):
  <https://github.com/opensearch-project/helm-charts/tree/opensearch-3.3.0/charts/opensearch>
- Gateway API v1.5.1: <https://github.com/kubernetes-sigs/gateway-api/releases/tag/v1.5.1>
- kgateway v2.3.11: <https://github.com/kgateway-dev/kgateway/releases/tag/v2.3.11>
- OpenBao Helm chart 0.25.6: <https://github.com/openbao/openbao-helm>
- podinfo 6.17.0: <https://github.com/stefanprodan/podinfo/releases/tag/6.17.0>
