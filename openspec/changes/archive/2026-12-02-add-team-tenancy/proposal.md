# Proposal: add team tenancy

## Why

OpenChoreo gives us tenancy building blocks (control-plane namespaces, Projects, environments,
role bindings, ThunderID groups, and project types that stamp quotas and network policies into
each cell), but nothing that says "these are our teams" and keeps the cluster in line with that
statement. Today a team would be onboarded by hand with a dozen `kubectl` and console steps, and
nothing would notice when one of those objects drifts or disappears.

The capstone also asks for "at least 3 teams with namespaces", a namespace that appears within
30 s of a team being created and goes away when the team is deleted, and an answer to the course
operator's two known defects: it was edge-triggered (no self-healing), and an unreachable source
wiped every team namespace. The `osp` CLI (next change) needs one place to read teams from when
it assigns an owner to a new app. This change makes teams versioned files, published from the
working tree, and reconciles them continuously and safely.

## What Changes

- New `teams/` folder: one `teams/<team>.yaml` per team with flat fields (name, display name,
  description, bare GitHub code-owner handles, members by ThunderID username, a per-cell quota and
  per-team limits on projects and components), the JSON Schema that is the public contract for
  tools, and a README with the derived names and tool obligations. Three seeded teams for the
  capstone: `platform`, `payments` and `catalogue`.
- New `teams-controller`: a small, standard-library-only Python controller that runs in the
  cluster and, on every 10 s pass, maps each team onto OpenChoreo and ThunderID:
  - a control-plane namespace `team-<name>` labelled `openchoreo.dev/control-plane=true`, with
    ownership labels and annotations and a quota on the number of Projects and Components;
  - copies of the platform's reference Environments and DeploymentPipeline from the `default`
    namespace, and a team Project `<name>`;
  - one ProjectReleaseBinding per environment for every Project in the team namespace (the
    golden path registers apps as Components in the team project; a tool or person that adds
    another Project leaves its bindings to the controller), carrying the team's
    per-cell quota and team name;
  - a ClusterAuthzRoleBinding that gives the ThunderID group `team-<name>` the `developer` role
    in its own namespace only, plus read access to cluster-level types;
  - a ThunderID group `team-<name>` whose members match the file. The team's projects name the
    portal owner `group:default/team-<name>`, the Group entity the portal's ThunderID module derives
    from that group; the v1.3.3 portal cannot sync ThunderID groups yet (spike 1.9), so
    `portal-groups` reports SKIP and the gap is recorded.
- Level-triggered reconciliation: create what is missing, restore drifted labels, fields and
  tampered bindings, and remove orphaned teams behind these guards: at most one removal started
  per pass; no removal at all when a snapshot would remove more than two teams, until the operator
  approves that exact snapshot hash; no removal while ThunderID is unavailable; a hard stop (no
  changes at all) when the source is missing, unreadable, mismatched, invalid or empty; and a hold
  on any team that still owns Components.
- New ClusterProjectType `team-project`: every cell of a team project carries the team label (with
  OpenChoreo's own labels always winning), a ResourceQuota, a LimitRange, a default-deny ingress
  policy and the observability layer's Prometheus scrape policy, and nothing that widens
  OpenChoreo's endpoint visibility. An extra ClusterRole lets OpenChoreo's data-plane agent apply
  the quota and LimitRange, which its stock role cannot.
- Two Kubernetes ValidatingAdmissionPolicies: a scope guard that confines the controller's
  identity to `team-*` names and namespaces (create, update and delete, with ownership marks
  required for deletes and a fixed shape for access bindings), and a policy that Projects in team
  namespaces must use `team-project`.
- A structured action log, a status ConfigMap, Events and Prometheus metrics.
- just recipes: `check-teams` (in `just check`), `validate-teams`, `test-team-model`,
  `install-team-tenancy`, `uninstall-team-tenancy`, `apply-teams`, `approve-team-removal`,
  `plan-teams`, `show-team-status`, `create-demo-users`, `show-demo-password`, `seed-teams`,
  `verify-teams` (read-only, stable check ids) and `test-team-tenancy` (live proof with throwaway
  teams and stable check ids: a team appears and disappears within 30 s, drift is repaired, the
  guards hold, cells are isolated).
- Documentation: `docs/team-tenancy.md` (operations, the team journey, check ids, spike results)
  and one ADR: teams are reconciled by a small in-cluster controller rather than a one-shot recipe.

## Capabilities

### New Capabilities

- `team-tenancy`: teams as code, their mapping onto OpenChoreo and ThunderID, cell quotas and
  network isolation, safe level-triggered reconciliation with observable status, and the team
  contract that tools consume.

### Modified Capabilities

None. `openspec/specs/` is empty; the capabilities this change relies on (`repository-workflow`,
`platform-foundation`, `platform-core`, `policy-guardrails`, `observability`,
`progressive-delivery`) are introduced by earlier changes and are not altered here.

## Impact

- New paths: `teams/`, `platform/team-tenancy/` (manifests, controller package, configuration),
  `scripts/team-tenancy/` (one `<recipe>.sh` entry script per recipe and the Python helpers),
  `tests/team-tenancy/`, `just/team-tenancy.just`, `docs/team-tenancy.md` and one ADR. Edited:
  root `justfile` (import, `check` gains `check-teams`, bring-up runs `seed-teams` last),
  `versions.env` (controller and probe images; `yq` and `kustomize` were already in both tool
  groups), `tools/pyproject.toml` and `tools/uv.lock` (mypy 2.4.1, first pinned here, beside the
  existing ruff 0.17.6, and reused by `add-osp-cli` and `add-capstone-demo`), `platform/openchoreo/credentials/credentials.json` (one derived entry for the
  controller's ThunderID credential, as `add-openchoreo-core` asks of later layers), `README.md`
  Layout and Roadmap rows and the team rows of `docs/capstone.md` (`AREA-3`, `AREA-4`, `GAP-4`,
  `RUB-T4`).
- New cluster objects: namespace `oss-platform-teams` (controller, source and status
  ConfigMaps, the derived IdP Secret), a ClusterRole and binding, the data-plane agent's quota
  ClusterRole and binding, two admission policies and their bindings, the ClusterProjectType
  `team-project`, and per team the objects listed above (three cells per team project).
- Depends on `add-openchoreo-core` (OpenChoreo v1.3.3 CRDs and controllers, ClusterDataPlane
  `default`, the reference environments and pipeline in `default`, ThunderID, the credentials
  tool and the `oss-platform-automation` client), on `add-observability` (the canonical
  scrape-access policy), on `add-progressive-delivery` (the pinned `kustomize`), on
  `add-policy-guardrails` (gator and the root-prevention policy for the offline check) and on the
  foundation's contracts (cluster `oss-platform`, port 8180 for the OpenChoreo gateway, no image
  builds on the server, `require_cluster`, `ensure_secret`). Team production cells keep the
  standard `openchoreo.dev/environment` label, so the guardrails police them like any other cell.
- `add-capstone-demo` registers `verify-teams` (and may register `test-team-tenancy`) with the
  check ids published in `docs/team-tenancy.md`.
- No new third-party dependency in the controller: it runs on a pinned upstream
  `python:3.14-slim` image digest with its code mounted from a ConfigMap, so nothing is built or
  pushed.

### Consumer obligations

Tools that read teams or create projects in team namespaces must:

- validate team files against `teams/team.schema.json` and read the flat fields `name`,
  `displayName`, `description`, `codeowners` (bare handles; add `@` when writing `CODEOWNERS`) and
  `members`;
- use namespace `team-<name>`, deployment pipeline `default` and, for any Project they create,
  ClusterProjectType `team-project`, and never create ProjectReleaseBindings (`osp` creates no
  Projects: it registers each app as a Component in the team project `<name>`);
- set the portal owner `group:default/team-<name>` on what they register;
- leave the recipe name `validate-teams` to this change.

`add-osp-cli` follows these rules. Spike 1.9 showed that the v1.3.3 portal cannot sync ThunderID
1.0.1 groups (no URL setting, a static token only, no members in the group list), so the
`portal-groups` check reports `skip` with that reason and the gap goes to the retrospective; no
setting is added to `add-openchoreo-core`.

### Out of scope

- Creating or managing real user identities (only demo users for the seeded teams), external
  IdP federation, and Kubernetes RBAC for people (they use the portal, `occ` and `osp`).
- Egress network policies, per-team dashboards and cost reports.
- Moving Components between teams (that is `osp app owner set --move`).
- A dedicated, narrower ThunderID client for the controller (a tracked follow-up in the ADR).

### Sources

- OpenChoreo v1.3 docs: control-plane namespace management, authorisation (roles, bindings,
  scopes), project types and project releases, Backstage ownership annotation
  (<https://openchoreo.dev/docs/>), and the v1.3.3 source tree
  (<https://github.com/openchoreo/openchoreo/tree/v1.3.3>: `api/v1alpha1`,
  `internal/labels/labels.go`, `internal/networkpolicy/networkpolicy.go`,
  `internal/controller/projectreleasebinding/controller_conditions.go`, the ProjectReleaseBinding
  and Environment finalizers, `install/helm/openchoreo-data-plane/templates/cluster-agent/clusterrole.yaml`,
  `install/helm/openchoreo-control-plane/templates/backstage/deployment.yaml`,
  `samples/getting-started`, `install/k3d/common/values-thunder.yaml`).
- OpenChoreo portal plugins: the ThunderID user and group catalogue module
  (<https://github.com/openchoreo/backstage-plugins/tree/main/plugins/catalog-backend-module-openchoreo-users>).
- ThunderID 1.0.1 group, user, OAuth2 and import APIs
  (<https://github.com/thunder-id/thunderid/tree/v1.0.1/api>).
- Kubernetes ValidatingAdmissionPolicy, the NamespaceLifecycle admission plugin, ResourceQuota
  object counts, NetworkPolicy, LimitRange and server-side apply (<https://kubernetes.io/docs/>).
