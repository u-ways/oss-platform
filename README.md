# oss-platform

[![CI](https://github.com/u-ways/oss-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/u-ways/oss-platform/actions/workflows/ci.yml)

An open-source internal developer platform for one server, built on
[OpenChoreo](https://github.com/openchoreo/openchoreo). A developer creates a service from a
template with one command, and the platform takes it from pull request to a canary release in
production, with policy guardrails, runtime security and observability on the way. It is built
in public, one OpenSpec change at a time, and doubles as a platform-engineering capstone (see
the [capstone coverage](docs/capstone.md)).

![The golden path: from a template to a canary release in production](docs/masterplan-1-golden-path.png)

The masterplan has three more pages: [the platform by plane](docs/masterplan-2-platform-by-plane.png),
[the build roadmap](docs/masterplan-3-build-roadmap.png) and
[the capstone proof](docs/masterplan-4-capstone-proof.png). Its source is
[`docs/masterplan.drawio`](docs/masterplan.drawio). To change the diagram, edit the `.drawio`
file in draw.io and run `just export-diagrams`.

## Quick start

You need a Linux x86-64 server with Docker, and a workstation with just 1.53 or later, ssh,
rsync and git. They can be the same machine.

```bash
just                    # list every recipe, grouped by where it runs
just install-tools      # install the pinned check tools into .tools/bin (checksum-verified, no sudo)
just check              # run every offline check, exactly as CI does
just setup-server       # sync this tree to the server, install its tools there and check the host
just create-cluster     # create the single-node k3d cluster on the server (idempotent)
just verify-foundation  # check the cluster layer end to end, one PASS or FAIL line per check
just create-platform    # bring the whole platform up: the cluster, then OpenChoreo and later layers
just verify-openchoreo  # check the OpenChoreo layer end to end
just verify-policies    # prove the Gatekeeper guardrails live (replays every policy example)
just verify-observability  # check Prometheus, Grafana, the dashboards and the PromQL checks
just verify-teams       # check the team tenancy: every team's namespace, cells, access and group
just open-grafana       # forward Grafana to http://localhost:3000 (password: just show-grafana-password)
just open-portal        # forward the portal, API, observer and apps to this workstation
just show-openchoreo-credentials  # the console logins, generated per cluster
just verify             # every layer's live checks in one table, with the capstone rubric
just run-golden-path --confirm=yes  # the demo app from osp app create to a production canary
just drill-capstone     # the canary drill on the demo app: split, promote, abort, automatic abort
just prove-capstone     # platform verify, golden path, teams controller proof, drill and a full verify
```

Every cluster host port binds `127.0.0.1` on the server. Reach cluster UIs through ssh tunnels on the
same port: see [`docs/access.md`](docs/access.md). The cluster layer, its health check, teardown
and reboot behaviour are described in [`docs/platform-foundation.md`](docs/platform-foundation.md),
OpenChoreo's planes, logins, occ, MCP and runbooks in
[`docs/platform-core.md`](docs/platform-core.md), and the Gatekeeper guardrails in
[`docs/policy-guardrails.md`](docs/policy-guardrails.md) with the policy catalogue in
[`policies/README.md`](policies/README.md), Falco's runtime detection in
[`docs/runtime-security.md`](docs/runtime-security.md), metrics, Grafana and the PromQL checks
in [`docs/observability.md`](docs/observability.md), and teams as code with the teams controller in
[`docs/team-tenancy.md`](docs/team-tenancy.md), with the team contract in
[`teams/README.md`](teams/README.md).

The [developer portal guide](docs/portal.md) covers the optional lab preview, Home,
Teams and guided service setup. Use the [service guide](docs/portal-services.md) to
compare releases and explore an API, or the [operations guide](docs/portal-operations.md)
to investigate a deployment, canary or dependency.

For asynchronous work, follow a [payment receipt](docs/queue.md) from the
Payments publisher to its worker through Platform's private development queue.
Run `just test-queue` locally or inspect the [application contract](examples/payments-receipts/asyncapi.yaml).
[Try Out](docs/portal-services.md#try-a-message-in-development) lets a team edit a
synthetic message, test it in development and copy the result for discussion.

Recipes in the `server` group run where the platform lives. From a workstation they sync this
working tree to the server over ssh and run the same recipe there; ignored files such as `.env`
never leave the workstation. The server's ssh host comes from `OSS_PLATFORM_SERVER` (default
`u-server`): copy [`.env.example`](.env.example) to `.env` and set your own host, or set it to
`local` to run server recipes on the machine you are on. Recipes in the `info` group, such as
`just show-ports`, print repository facts and run anywhere; the one exception that writes is
`just show-ports --update-docs`, which regenerates the ports table in `docs/access.md`. Recipes in
the `workstation` group, such as `just open-tunnels`, run only on the workstation.

## Manage teams

Run `just serve-teams` on the workstation. In the signed-in OpenChoreo portal, follow
**Create → Import to Catalog → Support → Teams** and pair the new tab with the code
from the terminal. From the same checkout, `just run-osp team list --live` shows the
same status. Plain `osp team list` still reads local files offline.

Both clients prepare one team file for review. After merge, the operator checks the
plan and publishes from updated `main`. The controller creates the resources or
removes the empty team. Follow the [team journey](docs/team-tenancy.md#team-journey)
or the [CLI examples](docs/osp-cli.md#request-a-team-change).

## Developer CLI

`osp` is the developer's command line on the workstation: `osp app create orders-api --team payments`
creates the repository from the template, records the owning team, registers the app with
OpenChoreo in the team's project and waits until it runs in `development`. Install it with
`just install-osp` (or `uv tool install` from this repository's `cli/` folder) and start with
`osp doctor`; the guide is [`docs/osp-cli.md`](docs/osp-cli.md).

The portal lists the component under **Catalog**. To list its HTTP API under **APIs** too,
[publish the OpenAPI definition](docs/osp-cli.md#publish-an-api-definition) through `workload.yaml`.

## Capstone

The platform doubles as a platform-engineering capstone. [`docs/capstone.md`](docs/capstone.md)
maps every capstone item to its code and proof. `just verify` reports the platform checks in one
table, and `just prove-capstone` runs the end-to-end proof. The
[recorded clean-rebuild proof](docs/evidence/capstone-proof.md) covers the controller.
The [portal and CLI rehearsals](docs/demo-script.md#team-walkthrough) require separate
lab permission and recordings. The ten-minute demo is
[`docs/demo-script.md`](docs/demo-script.md), the operator guide
[`docs/capstone-demo.md`](docs/capstone-demo.md), and what we learnt
[`docs/retrospective.md`](docs/retrospective.md).

## Layout

```text
.
├── AGENTS.md          binding rules for agents and contributors (CLAUDE.md imports it)
├── justfile           the only command surface; imports just/<capability>.just
├── just/              capability recipes: foundation.just (cluster, ports, tunnels),
│                      openchoreo.just (OpenChoreo install, verify, portal, occ, MCP),
│                      portal.just (portal tests, build, lab preview and restoration),
│                      queue.just (local proof and delegated receipt operations),
│                      policy-guardrails.just (Gatekeeper install, policies, verify),
│                      runtime-security.just (Falco install, alerts, live test, demo),
│                      observability.just (metrics, Grafana, PromQL checks, verify),
│                      progressive-delivery.just (Argo Rollouts, canaries, releases, drill),
│                      team-tenancy.just (team files, Teams API, controller, publishing and checks),
│                      osp-cli.just (the osp CLI's checks, install and run),
│                      capstone-demo.just (verify, golden path, drill, proof, demo)
├── versions.env       every tool and image pin, with its checksum or digest
├── .project-version   the release major version
├── .github/           CI and security workflows, rulesets and repository settings as code
├── docs/              masterplan, capstone coverage, access, the layers' operator guides,
│                      releasing guide and ADRs (docs/adr/)
│   └── evidence/      the committed capstone proof (just record-evidence)
├── openspec/          specs (openspec/specs/) and changes (openspec/changes/)
├── platform/          what the server runs, per layer
│   ├── foundation/    k3d config, port registry (ports.tsv), CoreDNS hairpin, probe workload
│   ├── openchoreo/    OpenChoreo values, manifests, vendored defaults, namespace contract
│   ├── portal/        OpenChoreo frontend, service views and operational diagnostics
│   ├── queue/         private JetStream configuration and receipt catalogue integration
│   ├── gatekeeper/    Gatekeeper Helm values and its Config (system-namespace exclusions)
│   ├── runtime-security/  Falco values and forwarding overlay, the platform rules, the
│   │                  falco-system namespace and the Falcosidekick NetworkPolicy
│   ├── observability/ metrics module overlay, Grafana values, network policies, dashboards,
│   │                  PromQL checks
│   ├── progressive-delivery/  Argo Rollouts kustomization, the rollout-service component
│   │                  type, the canary analysis, PodMonitor, agent role, probe and drill
│   └── team-tenancy/  the teams controller (Python package and its kustomization), RBAC,
│                      admission policies, the team-project type, the agent quota role
├── examples/          Payments receipt publisher, worker, AsyncAPI document and tests
├── verify/            the capstone proof's layer registry, proof catalogue and demo settings
├── teams/             one file per team, the team JSON Schema (the contract tools use) and README
├── policies/          one folder per admission policy: template, constraint, gator suite, examples
├── releases/          production release records: per component a ReleaseBinding and a snapshot
│                      per recorded release
├── scripts/           one script per recipe with logic, in scripts/<capability>/ for layers
│   ├── portal/        frontend staging, offline checks, packaging and lab preview
│   ├── queue/         cell discovery, installation, verification and scoped removal
│   ├── runtime-security/  the Falco recipes, the alert reader and the live checks (Python)
│   ├── observability/ the observability recipes, the PromQL runner and the manifest renderer
│   ├── progressive-delivery/  the delivery recipes, the release helpers and the canary drill
│   ├── team-tenancy/  the local Teams view and API, snapshot renderer and live checks
│   ├── capstone-demo/ the verify runner, capstone checks, golden path, drill and demo (Python)
│   └── lib/           shared helpers: common, report, delegate, kube, ports, tools
├── tests/             bats tests mirroring scripts/ (unittest modules for Python recipe logic),
│                      with fixtures in tests/fixtures/; tests/capstone-demo/ for the capstone proof
├── cli/               the osp developer CLI (a uv project for Python 3.14): src/osp/, offline tests
├── tools/             Python tools the checks use, ruff's rules included (a uv project)
├── NOTICE             attribution of the Apache-2.0 material (OpenChoreo, Argo Rollouts)
└── LICENSES/          licence texts of that material
```

## Roadmap

Each row is an OpenSpec change under [`openspec/changes/`](openspec/changes/). A row reads
Done once its change is archived.

| Change | Delivers | Status |
| --- | --- | --- |
| `bootstrap-repository` | Repository skeleton: command surface, server delegation, pinned tools, checks, CI, protection as code | Done |
| `add-platform-foundation` | Single-node k3d cluster on the server, host ports, tunnels, verify and teardown | Done |
| `add-openchoreo-core` | OpenChoreo control, data and observability planes, portal and ThunderID | Done |
| `add-policy-guardrails` | Gatekeeper guardrails: CVE data, coverage, non-root, production requires Argo Rollouts | Done |
| `add-runtime-security` | Falco on the modern eBPF probe with Falcosidekick, namespace-scoped platform rules, alert retrieval, an unattended live detection test and forwarding to observability | Done |
| `add-observability` | OpenChoreo's metrics module as the only Prometheus, Grafana with dashboards as code, Rollouts monitoring and PromQL checks | Done |
| `add-progressive-delivery` | Argo Rollouts canaries through the `rollout-service` component type, Prometheus analysis with automatic and fail-safe rollback, releases recorded in git, the canary drill | Done |
| `add-team-tenancy` | Teams as code, reconciled by a small level-triggered controller into OpenChoreo namespaces, projects, cells with quotas and default-deny ingress, access bindings and ThunderID groups, with guarded removal | Done |
| `add-osp-cli` | The `osp` developer CLI: create an app from the template, assign its team, register it with OpenChoreo and deploy it to development; list teams and apps, transfer ownership, validate, doctor | Done |
| `add-capstone-demo` | One `just verify` across every layer with the capstone rubric, the golden path from `osp app create` to a production canary, the canary drill on the demo app, the end-to-end proof and its evidence, the capstone map, demo script, retrospective and the as-built masterplan | Done |
| `publish-osp-api-schema` | Publish HTTP endpoint definitions in the portal from the OpenAPI files referenced by `workload.yaml` | Done |
| `add-team-lifecycle-interfaces` | Create, list and remove empty teams through the linked portal view and `osp`, with one reviewed file and observed reconciliation | Done |
| `clarify-team-evidence` | Align the guides, CLI hints and capstone evidence with reviewed publication and verified removal | Done |
| `resolve-portal-team-owners` | Publish one catalogue Group per managed team namespace and verify portal owner links | Done |
| `improve-portal-discoverability` | Personalise Home, find teams and their services, and preview a new service with `osp` | Done |
| `improve-service-experience` | Trace a service from source to releases, compare environments and explore its API | Done |
| `improve-operational-experience` | Investigate failures, canaries and service relationships in the selected environment | Done |
| `add-asyncapi-queue` | Follow a queued payment receipt from a private Platform broker to a Payments worker and its AsyncAPI contract | Done |
| `add-development-try-out` | Explore HTTP and message contracts and try requests in development | Planned |

## Contributing

Read [`AGENTS.md`](AGENTS.md) first: its rules bind people and agents alike. Releases are
described in [`docs/RELEASING.md`](docs/RELEASING.md), and decisions in
[`docs/adr/README.md`](docs/adr/README.md).

## Licence

MIT, see [`LICENSE`](LICENSE). Files vendored or derived from OpenChoreo and ThunderID keep
their Apache License 2.0, listed in [`NOTICE`](NOTICE) with the text in
[`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt).
