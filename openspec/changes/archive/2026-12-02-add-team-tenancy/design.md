# Design: add team tenancy

## Context

See `proposal.md` for the motivation and `specs/team-tenancy/spec.md` for the behaviour this
design must meet. The facts below shape the approach.

- **Platform state when this change lands.** The foundation gives a single-node k3d cluster
  `oss-platform` (k3s `v1.36.6-k3s1`), the kubeconfig `~/.local/state/oss-platform/kubeconfig`,
  `scripts/lib/` helpers (`require_cluster`, `ensure_namespace`, `ensure_secret`,
  `secret_value`), the port registry, and the rule that nothing is built or pushed on the server:
  platform images come from upstream registries. `add-openchoreo-core` installs OpenChoreo
  **v1.3.3** with ThunderID (chart 1.0.1), the ClusterDataPlane `default`, and the reference
  resources in the `default` namespace (Environments `development`, `staging`, `production`;
  DeploymentPipeline `default`; Project `default`). Its gateway answers on **8180**
  (`*.openchoreo.localhost:8180`) on the server and, through the CoreDNS hairpin, inside the
  cluster. It owns every platform credential in one Secret, `oss-platform-system/openchoreo-credentials`,
  managed by `scripts/openchoreo/credentials.py` from the map
  `platform/openchoreo/credentials/credentials.json`; later layers add a derived entry to that map
  instead of copying values. It also adds the client-credentials client `oss-platform-automation`
  bound to the OpenChoreo `admin` role for server-side automation.
- **Sibling layers.** `add-policy-guardrails` scopes workload policies by the namespace label
  `openchoreo.dev/environment` (staging, production) and tests them offline with gator.
  `add-observability` runs the only Prometheus in `openchoreo-observability-plane` and publishes the
  canonical scrape-access NetworkPolicy `allow-prometheus-scrape`
  (`platform/observability/scrape-access-networkpolicy.yaml`) that team cells must render.
  `add-progressive-delivery` adds the `deployment/rollout-service` ClusterComponentType, the pinned
  standalone `kustomize` v5.8.3 used for every render (including `just check` on the workstation,
  which has no kubectl), and its own cluster-agent RBAC file. `add-osp-cli` (next change) reads team
  files and registers each app as a Component in the team project `<name>`; it creates no Projects,
  because the `developer` role cannot.
- **Repository conventions (bootstrap).** `just` is the only command surface. A server recipe is a
  `[group('server')]` recipe whose body is `@scripts/on-server.sh {{ recipe_name() }} "$@"`, with
  its entry script `scripts/<capability>/<recipe>.sh` (here `scripts/team-tenancy/`; spike 1.1);
  only arguments travel to the server, never workstation
  environment variables. Every pin lives in `versions.env` (`<TOOL>_VERSION`,
  `<TOOL>_SHA256_LINUX_AMD64`), tools are grouped in `TOOLS_CHECK` and `TOOLS_SERVER`, and
  delegated runs put the installer's bin directory first on `PATH`. Area recipes live in
  `just/<area>.just`, manifests in `platform/<area>/`, helpers in `scripts/<area>/`, tests in
  `tests/<area>/`, docs in `docs/<area>.md`. `just check` runs offline in CI (`ubuntu-26.04`) and on
  the workstation. One decision per ADR. Each change updates the README Layout and Roadmap rows, the
  capstone map row and the ADR index.
- **OpenChoreo tenancy model (v1.3.3, verified in the docs and source).**
  - A Kubernetes namespace becomes an OpenChoreo namespace when labelled
    `openchoreo.dev/control-plane=true`. Cluster-scoped types (ClusterComponentType,
    ClusterTrait, ClusterWorkflow, ClusterDataPlane, ClusterProjectType) are visible in every
    such namespace. Each namespace needs its own Environments, DeploymentPipeline and Project.
  - Workloads never run in the control-plane namespace. Each Project gets one **cell**
    namespace per environment, `dp-<namespace>-<project>-<environment>-<hash>`, owned by that
    environment's **ProjectReleaseBinding**. The binding renders the Project's
    **(Cluster)ProjectType**, whose templates must include the cell Namespace and may add other
    resources. Cells carry the labels `openchoreo.dev/namespace`, `openchoreo.dev/project`,
    `openchoreo.dev/environment` and their UIDs (`internal/labels/labels.go`,
    `controller_render.go`). `oc_merge(a, b)` copies `b` over `a`.
  - Bindings report the conditions `Synced`, `NamespaceReady`, `ResourcesReady` and `Ready`
    (`projectreleasebinding/controller_conditions.go`); an apply failure shows as reason
    `ResourceApplyFailed`. `status.namespace` is set when rendering, before any apply, so it does
    not prove the cell is complete.
  - **Every data-plane write goes through the cluster agent** (`internal/clients/kubernetes`), with
    the agent's own RBAC. Its stock ClusterRole
    (`install/helm/openchoreo-data-plane/templates/cluster-agent/clusterrole.yaml`, the same at
    v1.3.3, main and v1.4.0-m.3) grants `networkpolicies` but neither `resourcequotas` nor
    `limitranges`, and the chart has no value to extend it.
  - OpenChoreo already renders an ingress NetworkPolicy for every component
    (`internal/networkpolicy/networkpolicy.go`): all declared ports from the same cell
    (project visibility); namespace-visibility ports from cells with the same
    `openchoreo.dev/namespace` and environment; internal and external ports only from pods
    labelled `openchoreo.dev/system-component` (the gateway).
  - Projects applied with `kubectl` must set `spec.type` (immutable). The OpenChoreo API's project
    create defaults `spec.type` to ClusterProjectType `default` when none is given. Bindings are
    never created behind our back: whoever applies a Project must apply its bindings. A binding with
    an empty `spec.projectRelease` is seeded once with the latest release; later pins are explicit.
  - Authorisation is OpenChoreo's own: `ClusterAuthzRoleBinding` and `AuthzRoleBinding` bind a JWT
    entitlement (`groups:<value>` for people) to roles with an optional namespace, project or
    component scope. Namespace-scoped grants do not show cluster-level types, so the docs pair them
    with the `cluster-reader` role. Default roles include `developer` (which may update
    ProjectReleaseBindings) and `cluster-reader`.
  - ThunderID issues the `groups` claim from its groups. Its management API (`/groups`,
    `/groups/tree/{ouPath}`, `/groups/{id}/members/add|remove`, `/users`, `/users/tree/{ouPath}`)
    takes a client-credentials token for the bootstrapped System application
    (`openchoreo-system-app`, scope `system`, resource `<publicUrl>/mcp`, ThunderID's own resource
    server).
  - The portal includes the catalogue module that syncs ThunderID users and groups into Backstage
    User and Group entities (`ThunderUserGroupEntityProvider`, every 600 s by default), named after
    the sanitised group name, so the group `team-payments` becomes `group:default/team-payments`.
    It runs only when the portal's `thunder.baseUrl` (`THUNDER_BASE_URL`) is set. Spike 1.9 found
    that the v1.3.3 chart has no setting for it, that the module takes only a static token while
    ThunderID 1.0.1's group API needs a short-lived System token, and that it reads members from a
    group list ThunderID does not fill, so the portal does not sync team groups (D15).
  - Deleting a control-plane namespace runs OpenChoreo's finalizers: the Environment finalizer
    waits until every binding and its RenderedRelease are gone, then the cells are deleted through
    the agent. The binding finalizer requeues every 5 s.
- **Kubernetes.** The NamespaceLifecycle admission plugin refuses DELETE of `default`,
  `kube-system` and `kube-public` in the mutating phase, before any ValidatingAdmissionPolicy runs,
  so those namespaces cannot prove a policy. A PATCH, including a server-side apply, reaches
  admission as CREATE or UPDATE.
- **Server.** Python 3.14.4, kubectl 1.37.1, no uv, no sudo. Its system yq (4.54.1) is not used:
  recipes run the pinned yq from `TOOLS_SERVER`, first on the delegated `PATH`.

## Goals / Non-Goals

**Goals:**

- A team exists because a versioned file says so, and the cluster follows that file within one
  10 s pass, including after hand-made drift.
- Nothing the platform did not create is ever changed or deleted, and an outage, a broken file or
  an empty folder can never remove teams.
- Teams fit OpenChoreo instead of working around it: every per-team object is an OpenChoreo,
  ThunderID or Kubernetes resource that the portal, `occ`, `osp` and the guardrails already
  understand, and no platform policy widens what OpenChoreo's endpoint visibility allows.
- One contract for tools: the team schema and derived names that `osp` consumes are published and
  tested here.
- The live proof (30 s appear and disappear, drift, guards, isolation) is one recipe that leaves
  the platform as it found it, and both it and the read-only verification report stable check ids.

**Non-Goals:**

- A general-purpose operator framework, a Team CRD, watches or leader election.
- Managing ThunderID users beyond the three demo users.
- Cross-namespace (team-wide) resource totals in one object: Kubernetes quotas are per namespace,
  so the resource quota applies per cell and the number of projects is capped instead (D7).

## Decisions

### D1. A team is an OpenChoreo control-plane namespace

Each team gets `team-<name>` with its own environments, pipeline, team project and bindings; apps
are Components in projects of that namespace (D11 gives the project model).

| Option | Why not |
| --- | --- |
| A Project per team in the shared `default` namespace | Access would hinge on project scopes inside one namespace, the portal would show every team's environments and pipelines together, and "teams with namespaces" would only be true of cells. |
| A plain Kubernetes namespace per team per environment (the course model) | OpenChoreo creates and owns workload namespaces (cells); a second set would sit empty beside them. |

The `team-` prefix reserves a name space for us: the controller never touches a namespace
outside it, and an admission policy enforces that (D6).

### D2. Teams are files; the cluster reads one published snapshot

`teams/<name>.yaml` is the source of truth. `just apply-teams` turns the whole folder into one
canonical JSON document and publishes it as the ConfigMap `oss-platform-teams/teams-source`,
annotated with its SHA-256 (`oss-platform.dev/source-sha256`). The controller reads only that
ConfigMap.

The folder is published from the working tree that the workstation synced to the server, so the
operating rule (in `docs/team-tenancy.md`) is to publish from an up-to-date `main` after review.
Nothing on the server can check that, because the sync carries no `.git`; instead the
`teams-in-sync` check (D16) compares the rendered working tree with the published hash and the live
objects, so an unpublished or unmerged edit is visible rather than silent.

| Option | Why not |
| --- | --- |
| A `Team` CRD applied with `kubectl apply -f teams/` | Removing a file would not remove its object without pruning, so the recipe would need the same orphan logic and guards twice. `osp` also wants plain files. |
| The controller pulls the git repository | Only merged changes would apply, the demo would wait on CI, and the cluster would need outbound GitHub access. |
| OpenChoreo's API as the store | It has no notion of members, code owners or quotas. |

A snapshot is atomic: "this is every team" is one write, which is what makes orphan detection
safe and lets "missing", "invalid" and "empty" be detected as such instead of looking like "no
teams".

### D3. A small in-cluster controller, not a one-shot recipe

The controller runs one pass every 10 s. Recipes publish, approve, preview and inspect; they never
write team objects themselves.

| Option | Why not |
| --- | --- |
| `just apply-teams` renders and applies manifests directly (simplest) | It is level-triggered only while someone runs it: a namespace deleted at 10:00 stays deleted until the next manual run, so the capstone's self-healing claim and its "operator" item would rest on a person. The delete guards would also run with full admin rights instead of a fenced service account. |
| A kopf or client-go operator with watches | Needs a built image and registry (the foundation rules out building on the server), adds dependencies to scan, and watches buy nothing at three teams: 10 s polling already meets the 30 s bound with margin. |
| kro or Metacontroller mapping a Team resource to objects | One more platform component, and neither can manage ThunderID groups or apply rate-limited, approval-gated deletion. |

Polling is level-triggered by construction (every pass lists everything) and survives missed
events, restarts and outages without bookkeeping. A pass over three teams makes roughly 40 read
calls and no writes to team objects when converged.

### D4. Standard-library Python on a pinned upstream image, code from a ConfigMap

The controller package `platform/team-tenancy/controller/teams_controller/` uses only the Python
standard library (3.12 or newer) and runs on
`docker.io/library/python:3.14.10-slim-trixie@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604`.
A kustomize `configMapGenerator` turns the package into the ConfigMap `teams-controller-code`
(name suffixed with a content hash), mounted read-only at
`/opt/teams-controller/teams_controller`; the container runs
`python -B -u -m teams_controller run` with `workingDir: /opt/teams-controller`. A code change
changes the hash, which rolls the Deployment.

| Option | Why not |
| --- | --- |
| Build `teams-controller` and push it to GHCR from CI | Live verification happens on the server before merge, and the server never holds registry credentials; it would also add a release pipeline for one small process. |
| A bash loop with kubectl, curl and jq | The plan logic (guards, diffs, adoption) needs real unit tests; jq pipelines are hard to test and easy to get wrong. |
| PyYAML or the Kubernetes client in the image | Needs `pip install` at start or a built image. The controller reads JSON only (D12), and the Kubernetes calls it needs are a handful of REST requests. |

The same package runs on the server's `python3` for `render-source` and `validate`, and in CI and
on the workstation for unit tests, so there is one implementation of the team rules. It is linted
with ruff and type-checked with mypy (strict) in `check-teams`, like the repository's other
Python.

### D5. Server-side apply, only when something differs

Every desired object is a plain dict. Each pass lists what exists, compares the desired fields
as a subset of the observed object (labels and annotations key by key, everything else by
value), and sends a server-side apply
(`PATCH …?fieldManager=oss-platform-teams&force=true`, `Content-Type:
application/apply-patch+yaml`) only when they differ or the object is missing. Labels someone
strips are re-asserted because our field manager owns them; extra labels added by other tools
survive.

One field is compared exactly rather than as a subset: a binding's `spec.environmentConfigs`. It is
schemaless in the binding CRD, so server-side apply merges it key by key and an apply that omits a
foreign key never removes it. When the observed map has keys we do not set, the controller first
sends a JSON merge patch that sets those keys to `null`, then applies. A converged pass therefore
makes no writes to team objects, and `plan-teams` can print an exact diff.

### D6. Ownership marks, guards and an admission fence

- **Managed object**: name starts with `team-` and carries the label
  `app.kubernetes.io/managed-by=oss-platform-teams` **or** the annotation
  `oss-platform.dev/team`. Either mark is enough, so an orphan whose label was stripped is still
  ours. A ThunderID group is managed when its name starts with `team-` and its description
  starts with `managed-by=oss-platform-teams;`.
- **Adoption**: a `team-<name>` namespace (or group) without marks, for a team that is in the
  snapshot, is adopted by applying the marks. Unmarked objects for teams not in the snapshot are
  never touched.
- **Orphans**: the set of team names that have a managed namespace, a managed
  ClusterAuthzRoleBinding or a managed group, minus the snapshot's teams. Computing the union means
  a leftover piece of any kind (for example a group whose namespace is already gone) is still found
  and removed on a later pass. A team whose namespace is Terminating is `removing` and is not
  counted again.
- **Source checks, in this order** (the first failure is the reported reason): the ConfigMap or its
  key is missing (`source-unavailable`); the value is not JSON (`source-unreadable`); its SHA-256
  differs from the annotation (`source-hash-mismatch`); a team fails validation
  (`source-invalid`, naming the team); the team list is empty (`source-empty`). Any of them is a hard
  stop: no create, update or delete anywhere in that pass. `allowEmptySource` is `false` and only an
  operator can change it by redeploying.
- **Guards on removal, in order**: (1) the hard stop above, and `reference-missing` (D8); (2) no
  removal when the cluster could not be listed completely in this pass; (3) no removal while
  ThunderID is unavailable: every orphan is `deferred: idp-unavailable`, so a removal never deletes
  the access binding and namespace but leaves the group behind; (4) mass removal: if more than
  `massRemovalThreshold: 2` teams are orphaned (not counting those already removing), remove none
  until the source ConfigMap's annotation `oss-platform.dev/approve-mass-removal` equals the current
  snapshot hash; (5) hold any orphan whose namespace has Components, or whose Component count could
  not be read; (6) start at most `maxRemovalsPerPass: 1` removal per pass, in name order; the rest are
  `deferred`.
- **Removal order**: the ClusterAuthzRoleBinding (access ends first), the ThunderID group, then the
  namespace (OpenChoreo's finalizers remove the cells). Spike 1.5 measured an empty team namespace
  NotFound after 18 to 20 s, so this order stays and the controller never deletes bindings.

**Admission fence.** RBAC cannot scope verbs by name or label, so a ValidatingAdmissionPolicy
`oss-platform-teams-scope-guard` (`failurePolicy: Fail`, `validationActions: [Deny]`) applies only
when `request.userInfo.username == "system:serviceaccount:oss-platform-teams:teams-controller"`
and checks:

| Operation | Resources | Rule |
| --- | --- | --- |
| CREATE, UPDATE, DELETE | `namespaces`, `clusterauthzrolebindings.openchoreo.dev` | the object's name starts with `team-` |
| DELETE | the same | the old object carries either mark |
| CREATE, UPDATE | `clusterauthzrolebindings.openchoreo.dev` | `spec.entitlement` is `{claim: groups, value: <metadata.name>}`, `effect: allow`, and every role mapping is either `developer` scoped to namespace `<metadata.name>` or `cluster-reader` without scope |
| CREATE, UPDATE | `environments`, `deploymentpipelines`, `projects`, `projectreleasebindings` (`openchoreo.dev`), `resourcequotas` | `request.namespace` starts with `team-` |

Reading `default` (the reference objects) stays allowed, since reads never reach admission. A bug in
the plan code therefore cannot delete or relabel `openchoreo-control-plane`, edit the reference
Environments, or grant `admin` to a group. Every denial message starts with the policy name. The
proofs use namespaces NamespaceLifecycle does not protect (`openchoreo-control-plane`, a throwaway
unmarked `team-e2e-unmarked-<hex>`) for DELETE, and `default` only for UPDATE.

Alternatives: RBAC alone (cannot express the fence), Gatekeeper for the fence (fails open by
design in this platform, and its scope is workloads), and count-based guards only (the course
lesson: an empty or failed source must stop everything, not delete within a budget).

### D7. Quotas and isolation through a ClusterProjectType

`platform/team-tenancy/cluster-project-type.yaml` defines `team-project`. Outline:

```yaml
apiVersion: openchoreo.dev/v1alpha1
kind: ClusterProjectType
metadata:
  name: team-project
  labels: {openchoreo.dev/name: team-project, app.kubernetes.io/part-of: oss-platform}
  annotations:
    openchoreo.dev/display-name: Team project
    openchoreo.dev/description: Cell with the team's per-cell quota, default limits and default-deny ingress.
spec:
  environmentConfigs:
    openAPIV3Schema:
      type: object
      additionalProperties: false
      required: [team]
      properties:
        team: {type: string}
        cpu: {type: string, default: "8"}
        memory: {type: string, default: "16Gi"}
        pods: {type: integer, minimum: 1, maximum: 200, default: 60}
  validations:
    - rule: ${metadata.projectNamespace == "team-" + environmentConfigs.team}
      message: team must match the project's team namespace
    - rule: ${environmentConfigs.cpu.matches('^([0-9]+(\\.[0-9]+)?|[0-9]+m)$')}
      message: cpu must be cores ("2", "0.5") or millicores ("500m")
    - rule: ${environmentConfigs.memory.matches('^[0-9]+(Mi|Gi)$')}
      message: memory must be whole Mi or Gi
  resources:
    - id: cell-namespace            # mandated; platform labels are merged last and always win
      template:
        apiVersion: v1
        kind: Namespace
        metadata:
          name: ${metadata.namespace}
          labels: ${oc_merge({"oss-platform.dev/team": environmentConfigs.team}, metadata.labels)}
    - id: team-quota                # ResourceQuota: limits.cpu, limits.memory, pods
    - id: team-limits               # LimitRange: default 500m/512Mi, defaultRequest 50m/128Mi
    - id: deny-ingress-by-default   # NetworkPolicy: podSelector {}, policyTypes [Ingress]
    - id: allow-prometheus-scrape   # add-observability's scrape-access policy, verbatim
```

- **No free-form labels.** The only team input to the cell's labels is the typed `team` value, the
  validation pins it to the project's namespace, and OpenChoreo's own labels are merged last. A team
  member with `projectreleasebinding:update` therefore cannot relabel a production cell as
  development (out of the guardrails' scope) or claim another team's `openchoreo.dev/namespace`
  (which would satisfy OpenChoreo's namespace-visibility rule). Any other key a member adds to
  `environmentConfigs` is rejected by the schema or removed by the controller (D5), and a changed
  `cpu`, `memory` or `pods` is restored within one pass.
- **Ingress.** NetworkPolicies are additive, so a cell-wide allow would widen every component's
  endpoint visibility (a project-only endpoint would become reachable from the team's other
  projects). The type therefore adds only two policies: `deny-ingress-by-default`, which closes pods
  that no component policy selects (Jobs, ad hoc pods), and the observability layer's
  `allow-prometheus-scrape`, rendered from `platform/observability/scrape-access-networkpolicy.yaml`
  with its pod selector (component pods only) and source selector (Prometheus pods in
  `openchoreo-observability-plane`). An offline test compares the two specs. Traffic between
  components and from the gateway is governed by OpenChoreo's endpoint-visibility policies alone;
  the gateway reaches internal and external endpoints through their `openchoreo.dev/system-component`
  rule. Egress stays open (DNS, JWKS and outbound calls would otherwise need a list we cannot keep
  honest yet).
- **Agent RBAC.** `platform/team-tenancy/cluster-agent-rbac.yaml` adds the ClusterRole
  `oss-platform:cluster-agent-quotas` (`""` `resourcequotas` and `limitranges`: get, list, watch,
  create, update, patch, delete) and a ClusterRoleBinding to the ServiceAccount
  `cluster-agent-dataplane` in `openchoreo-data-plane`. It is a separate file from
  `add-progressive-delivery`'s agent role, so a chart upgrade or the other layer cannot wipe it, and
  it is applied before the ClusterProjectType. Without it every team binding fails with
  `ResourceApplyFailed`. The gap is recorded as an upstream issue in `docs/team-tenancy.md`.
- **Team-wide limits.** The team namespace gets one ResourceQuota, `team-objects`, with
  `count/components.openchoreo.dev: <quota.components>` and
  `count/projects.openchoreo.dev: <quota.projects>`. Releases, bindings and other objects OpenChoreo
  writes are deliberately not counted, so a quota can never block OpenChoreo's own controllers. With
  one Project per app (allowed, though `osp` uses the team project, D11), a
  team's ceiling per environment is `quota.projects` × the per-cell quota; the team file and
  `teams/README.md` say so.

Changing the type is one reviewed edit; it cuts a new ProjectRelease for every team project, and the
controller advances the pins (D11).

| Option | Why not |
| --- | --- |
| ResourceQuota and NetworkPolicy in `team-<name>` | No pods run there; it would limit nothing. |
| The controller writes quotas into cells directly | Cells are owned by OpenChoreo's bindings; a second writer would fight their apply and leak objects when cells are recreated. |
| An allow rule for "same team and environment" | Overrides each developer's endpoint visibility, as above. |
| Per-component policies through a Trait | Ties team infrastructure to whichever component includes the trait, which is exactly what project types replaced. |
| A free-form `namespaceLabels` map | Lets anyone who can edit a binding override platform labels. |

A second admission policy, `oss-platform-teams-project-type` (all users), rejects CREATE of a
Project in a namespace labelled `app.kubernetes.io/managed-by=oss-platform-teams` unless
`object.spec.type.kind == "ClusterProjectType" && object.spec.type.name == "team-project"`, with
the message "projects in team namespaces must use ClusterProjectType team-project; create them with
osp or occ". Without it, a project created with the `default` type would get cells with no quota or
isolation. Because the API defaults a missing type to `default`, a portal form that offers no type
is refused with that message; spike 1.8 records what the portal does, and `docs/team-tenancy.md`
tells users to create projects with `osp` or `occ`.

### D8. Team environments mirror the reference environments

For each team the controller copies, from the reference namespace `default`, every Environment
referenced by the DeploymentPipeline `default` (its `spec`, `openchoreo.dev/display-name` and
`openchoreo.dev/description`) and the pipeline itself. Whatever `add-openchoreo-core` or
`add-progressive-delivery` configure (data plane, gateway overrides, names) applies to teams
without a second definition. If the reference pipeline or one of its environments is missing,
the pass stops with `stopped: reference-missing` and changes nothing. Hard-coding the three
environments in the controller configuration was rejected: it would drift silently from the
platform's own definition. `Environment.spec.dataPlaneRef` is immutable; the mirror only ever
sets the same value.

### D9. Access: one ClusterAuthzRoleBinding per team

```yaml
apiVersion: openchoreo.dev/v1alpha1
kind: ClusterAuthzRoleBinding
metadata:
  name: team-payments
  labels: {app.kubernetes.io/managed-by: oss-platform-teams, oss-platform.dev/team: payments}
  annotations: {oss-platform.dev/team: payments}
spec:
  entitlement: {claim: groups, value: team-payments}
  roleMappings:
    - roleRef: {kind: ClusterAuthzRole, name: developer}
      scope: {namespace: team-payments}
    - roleRef: {kind: ClusterAuthzRole, name: cluster-reader}
  effect: allow
```

This is the docs' own pattern for "namespace-scoped role plus cluster visibility". A namespaced
`AuthzRoleBinding` would also need a cluster-scoped binding for `cluster-reader`, so it saves
nothing; cluster scope also lets the scope guard check its exact shape. Team members are not added
to the platform-wide `developers` group, which would grant `developer` everywhere.

### D10. ThunderID groups through the management API

The controller uses ThunderID's REST API in the organisation unit `default`
(`GET/POST /groups/tree/default`, `PUT/DELETE /groups/{id}`, `GET /groups/{id}/members`,
`POST /groups/{id}/members/add|remove`, `GET /users?filter=username eq "<u>"`) with a
client-credentials token for the System application (`scope=system`,
`resource=http://thunder.openchoreo.localhost:8180/mcp`), cached until 60 s before expiry and
refreshed on HTTP 401. Base URL in the cluster:
`http://thunder-service.thunder.svc.cluster.local:8090`. Only members of type `user` are
managed; group or app members someone adds by hand are left alone. Group description:
`managed-by=oss-platform-teams; team=<name>; <displayName>`.

**Credentials.** Following `add-openchoreo-core`'s contract, this change adds one derived entry to
`platform/openchoreo/credentials/credentials.json`: source key `thunder-system-app-client-secret`
→ `oss-platform-teams/teams-controller-idp: client-secret`. `install-team-tenancy` applies the
namespace first, then runs `credentials.py ensure`, which writes every derived Secret through
standard input with server-side apply, so a rotated source value updates the copy on the next
install. The client id (`openchoreo-system-app`) is plain configuration. The Secret is mounted as a
read-only volume and the controller re-reads the file each time it mints a token, so a rotated
secret is picked up after the kubelet refreshes the volume, without a restart. The
`idp-credentials-current` check compares the SHA-256 of the source key and the copy in memory and
prints neither. Spike 1.2 confirms that `credentials.py ensure` creates or tolerates the target
namespace; if it does not, the fallback is a stdin-only copy in `install-team-tenancy`
(`credentials.py get` into a variable, a Secret built by `python3`, `kubectl apply --server-side -f
-`), run on every install.

| Option | Why not |
| --- | --- |
| Groups in the ThunderID chart's `bootstrap.scripts` | Applied only by the pre-install hook on first install: not reconcilable, and owned by another change. |
| The declarative `/import` API | Upserts by id, but its document format differs between the API examples and the bootstrap files, and it has no "list what I own" for orphan removal. |
| A dedicated ThunderID application for the controller | Better isolation, but it needs the same system credential to create it and a role assignment flow; recorded as a tracked follow-up in the ADR. |

The System client is full ThunderID administration. Its copy is readable by anyone who can read
Secrets in `oss-platform-teams` or exec into the controller pod. This change grants neither to anyone
(the controller's own role excludes Secrets and `pods/exec`; people have no Kubernetes RBAC), so on
this cluster that means cluster administrators, plus OpenChoreo's data-plane agent, whose upstream
ClusterRole can read Secrets and exec into pods everywhere. The narrower client is the follow-up.

### D11. Bindings for every project, pins advanced by the platform

**Project model.** The controller always creates the team project `<name>`: it gives every team
its three cells as soon as it is declared (the capstone's "teams with namespaces" and the 30 s and
120 s proofs need them), and it is where `osp` registers every app as a Component (the `developer`
role cannot create Projects, so `osp` creates none; see `add-osp-cli` D6). Anyone allowed to create
more Projects in `team-<name>` (a platform engineer, the portal or `occ`) must use
`team-project` and never creates ProjectReleaseBindings.

For every Project in a team namespace and every environment in the pipeline, the controller
ensures one ProjectReleaseBinding: if a binding for that project and environment exists under any
name it is patched, otherwise `<project>-<environment>` is created. Desired fields: labels
`openchoreo.dev/project` and `openchoreo.dev/environment`; `spec.owner.projectName`;
`spec.environment`; `spec.environmentConfigs` `{team, cpu, memory, pods}` (exact, D5); and
`spec.projectRelease` set to the Project's `status.latestRelease.name` once that exists (omitted
before, so OpenChoreo seeds it). The project type has no developer parameters, so its releases are
pure platform infrastructure and advancing them is ours to do. Projects whose type is not
`team-project` (created before the admission policy) are reported as `project-type-mismatch` and not
touched.

Leaving bindings to `osp` was rejected: projects created in the portal or with `occ` would get no
cells, and the cell quota would depend on which tool made the project.

### D12. One YAML parser: the pinned yq; the cluster sees canonical JSON

`scripts/team-tenancy/render-source.sh` runs `yq -o=json -I=0 '.' teams/<file>.yaml` per file with
the yq that `bootstrap-repository` pins (`YQ_VERSION=4.54.3`, `YQ_SHA256_LINUX_AMD64`). `yq` is already in
`TOOLS_CHECK`, and `add-openchoreo-core` puts it in `TOOLS_SERVER` (this change adds it only if it is
missing), so the server, CI and the workstation
run the same binary. The script wraps each document with its file name and pipes the list to
`python3 -m teams_controller render-source`, which validates, applies defaults, sorts teams by name
and members alphabetically, and prints the canonical snapshot (sorted keys, `(",", ":")`
separators, UTF-8) and its SHA-256:

```json
{"schemaVersion":1,"teams":[{"codeowners":["u-ways"],"description":"Card payments and refunds.","displayName":"Payments","members":["payments-dev@example.org"],"name":"payments","quota":{"components":20,"cpu":"4","memory":"8Gi","pods":40,"projects":10}}]}
```

`render-source` refuses an empty folder; `validate` accepts it (it prints "no teams"), so only
publishing needs a team. Only `teams/*.yaml` are team files; a `*.yml` file or a YAML file in a
subfolder of `teams/` is an error, so a mistyped extension is never silently ignored. `README.md` and
`team.schema.json` are not team files.

Two validators, one rule set:

- `check-teams` (workstation and CI only) runs `check-jsonschema` 0.40.0 from `tools/.venv`
  against `teams/team.schema.json` (JSON Schema 2020-12, `additionalProperties: false`), and the
  controller model. A unit test runs both over `tests/team-tenancy/fixtures/{valid,invalid}/` and
  fails if they disagree.
- Server recipes (`apply-teams`, `plan-teams`) validate with `python3 -m teams_controller validate`
  only, because the server has no uv and no `tools/.venv`. A BATS test asserts they never call
  `check-jsonschema`.

PyYAML was rejected because it parses YAML 1.1 (`no` becomes `false`) while yq and `osp`'s
ruamel.yaml parse YAML 1.2, and the server and CI would then read the same file differently.

Every render of `platform/team-tenancy/` uses the standalone `kustomize build` pinned by
`add-progressive-delivery` (`KUSTOMIZE_VERSION=5.8.3`), never `kubectl kustomize`; this change
makes sure `kustomize` is in both `TOOLS_CHECK` and `TOOLS_SERVER`.

### D13. Team file format

```yaml
# yaml-language-server: $schema=./team.schema.json
name: payments                 # 2-24 chars: ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ and ends alphanumeric
displayName: Payments          # 1-64 characters
description: Card payments and refunds.   # optional, up to 256 characters
codeowners: [u-ways]           # 1-10 bare GitHub user handles (no "@"): ^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$
members:                       # optional ThunderID usernames, unique, ^[A-Za-z0-9._%+@-]{1,128}$
  - payments-dev@example.org
quota:                         # optional; every key optional
  cpu: "4"                     # per cell (one project in one environment): limits.cpu, default "8"
  memory: 8Gi                  # per cell: limits.memory, default "16Gi"
  pods: 40                     # per cell: 1-200, default 60
  projects: 10                 # Projects in team-<name>, team project included: 1-50, default 10
  components: 20               # Components in team-<name>: 1-100, default 20
```

Seeded teams: `platform` (Platform; member `platform-dev@example.org`), `payments` (Payments;
`payments-dev@example.org`), `catalogue` (Catalogue; `catalogue-dev@example.org`), all with
`codeowners: [u-ways]` and the default quota except `payments` (`cpu "4"`, `memory 8Gi`,
`pods 40`) so the quota path is exercised with a non-default value.

### D14. The contract tools consume

`teams/team.schema.json` is the public contract: tools validate team files against it rather than
writing a third validator. `teams/README.md` restates it with the derived names, and
`tests/team-tenancy/fixtures/valid/payments.yaml` is the reference file that consumers' tests
parse.

| Item | Value for `payments` |
| --- | --- |
| Team file fields | flat: `name`, `displayName`, `description`, `codeowners`, `members`, `quota` |
| Code owners | `codeowners` handles, bare, in file order; consumers add `@` when writing `CODEOWNERS` |
| Control-plane namespace | `team-payments` |
| Deployment pipeline | `default` (mirrored into the team namespace) |
| Project type for every project | ClusterProjectType `team-project` (enforced at admission) |
| Team project | `payments` |
| Apps | Components in the team project `payments` (the `osp` golden path); any extra Project has any name, type `team-project` and no bindings (the controller adds them) |
| Bindings | `<project>-<environment>` unless one already exists |
| Cells | `dp-team-payments-<project>-<environment>-<hash>` (OpenChoreo naming) |
| ThunderID group / JWT `groups` value | `team-payments` |
| Access binding | ClusterAuthzRoleBinding `team-payments` |
| Portal owner | `backstage.io/owner: group:default/team-payments` (the Group entity the portal's ThunderID module would derive from the group; the v1.3.3 portal does not sync it, D15); app repositories' `catalog-info.yaml` keeps the template's form `group:default/payments` |
| Label on namespace and cells | `oss-platform.dev/team: payments` |

The recipe `validate-teams` belongs to this change. `add-osp-cli` reads the flat fields above,
uses namespace `team-<name>` and the team project, sets the portal owner
`group:default/team-<name>` on its Components, leaves bindings to the controller, and defines no
recipe of its own named `validate-teams`.

### D15. Portal team groups: the owner is set, the sync is a recorded gap

The team project's owner annotation points at `group:default/team-<name>`, the name the portal's
ThunderID catalogue module gives the Group entity it derives from the ThunderID group
`team-<name>`, so the owner resolves as soon as the portal can sync groups and no extra catalogue
registration is needed. Spike 1.9 found that the v1.3.3 portal cannot sync ThunderID 1.0.1 groups:
the chart has no setting for the ThunderID URL, the module takes only a static token while
ThunderID's group API needs a short-lived system token, and the group list carries no members. So
this change makes no edit to `add-openchoreo-core`; the `portal-groups` check reports `skip` with
that reason, `docs/team-tenancy.md` records the gap, and the gap goes to the retrospective.

### D16. Live proofs and stable check ids

`scripts/team-tenancy/verify_teams.py` and `test_team_tenancy.py` are standard-library Python run
with the server's `python3`. They call `kubectl` (foundation kubeconfig), import `teams_controller`
for rendering and the ThunderID adapter, and reach ThunderID through
`http://thunder.openchoreo.localhost:8180` with credentials read through `credentials.py get` and
held in memory. Each check prints one `PASS`, `FAIL` or `SKIP` line with its id and, when
`VERIFY_ROWS` is set, appends the platform row (the format of add-platform-foundation's `report.sh`, D11)
`{"v":1,"check":"<id>","status":"pass|fail|skip|manual","seconds":…,"detail":"…"}`. The ids below
are the contract `add-capstone-demo` registers; ids are unique across both recipes, and renaming one
is a breaking change.

`verify-teams` (read-only):

| Check id | Passes when |
| --- | --- |
| `controller-ready` | Deployment available, one replica, `Recreate`, a pass within the last 30 s with outcome `converged` |
| `controller-hardened` | security context as in the manifests, image reference with a digest, liveness and readiness on `/healthz` with period 10 s and failure threshold 3 |
| `action-log` | the last 60 s of the controller log hold an `action=pass outcome=converged` line and every line parses as `key=value` pairs |
| `teams-in-sync` | the team names in `teams/*.yaml`, the published snapshot, the managed `team-*` namespaces, the OpenChoreo API's namespace list (prefix `team-`), the managed ClusterAuthzRoleBindings and the managed ThunderID groups are equal sets, and the local render hash equals the published hash; on failure it names each extra or missing team per interface |
| `namespace-marks` | every team namespace has its labels and annotations |
| `scaffolding` | environments, pipeline, team project and one binding per project and environment |
| `cells-ready` | every team binding has `Ready=True` and `ResourcesReady=True` and a `status.namespace` that exists |
| `cell-labels` | every cell has the OpenChoreo labels with the right values and `oss-platform.dev/team` |
| `cell-quota` | every cell's ResourceQuota equals the team's per-cell quota |
| `cell-limits` | every cell has the LimitRange |
| `cell-netpol` | every cell has exactly `deny-ingress-by-default` and `allow-prometheus-scrape` from the type, besides the per-component policies that OpenChoreo and the component types render (OpenChoreo's endpoint policies, and `rollout-service`'s `<component>-prometheus-scrape`, which admits only Prometheus) |
| `team-objects-quota` | `team-objects` holds the team's `components` and `projects` limits |
| `agent-quota-rbac` | `kubectl auth can-i create resourcequotas` and `limitranges` as the agent in a team cell: yes |
| `access-bindings` | every ClusterAuthzRoleBinding has the D9 shape |
| `groups-in-sync` | every ThunderID group's user members equal the file's existing members |
| `portal-groups` | the portal catalogue lists Group `team-<name>` with the file's members (allowing one sync period); `skip` with the reason while the portal sync is not configured (D15) |
| `idp-credentials-current` | SHA-256 of the source key equals that of the controller's copy |
| `authz-allow` | `component:create` in `team-payments` for `groups: team-payments` is allowed |
| `authz-deny` | the same in `team-catalogue` is denied |
| `delete-guard` | a server dry-run delete of `openchoreo-control-plane` as the controller is denied by `oss-platform-teams-scope-guard` |
| `scope-guard` | a server dry-run patch of namespace `default` as the controller is denied by the same policy |
| `project-type-guard` | a server dry-run Project of type `default` in `team-payments` is denied with a message naming `team-project` |
| `least-privilege` | `kubectl auth can-i` as the controller: no to deployments, pods, `pods/exec`, Secrets in `team-payments` and `oss-platform-teams` |
| `unchanged` | the snapshot hash, the labels, annotations and spec of every team-owned object (namespaces, quotas, environments, pipelines, projects, bindings, access bindings) and every group's members are the same after the run as before it |

`unchanged` compares content, not `resourceVersion`, because OpenChoreo and the quota controller
bump resource versions with status writes.

`test-team-tenancy` steps (throwaway teams `e2e-<letter>-<6 hex>`, written `e2e-a` and so on below;
every pod runs with `runAsUser: 65534`, `runAsNonRoot` and dropped capabilities so runtime security
stays quiet):

| Step | Check ids | What it does |
| --- | --- | --- |
| 1 | `team-appears-30s`, `cells-ready-120s`, `project-bindings-30s` | Publish canonical + `e2e-a`; poll every 1 s until the namespace (with marks), team project, access binding and group exist: at most 30 s. All three cells `Ready`: at most 120 s. Create a second Project `e2e-a-other` (type `team-project`, no bindings, as `osp` would): its three bindings within 30 s. |
| 2 | `drift-repaired`, `binding-tamper-reverted` | Delete the `e2e-a` namespace, strip the managed-by label, delete the group in ThunderID, remove a member: each repaired within 30 s. With the guardrails installed, merge-patch the production binding of `e2e-a` with `namespaceLabels: {openchoreo.dev/environment: development}`: denied at admission, with `protect-cell-environment-labels` named in the answer (without the constraint the detail says the override was not tried). Then merge-patch it with `cpu: "64"` and a non-protected foreign key `namespaceLabels: {e2e-foreign: x}`: both reverted within 30 s, and the production cell's `openchoreo.dev/environment` stays `production` throughout (polled every 1 s). |
| 3 | `quota-follows` | Change `e2e-a` `quota.cpu`; every cell quota follows within 60 s. |
| 4 | `limitrange-defaults`, `cell-isolation`, `scrape-allowed` | A busybox (`TEAMS_PROBE_IMAGE`) probe pod running `httpd` on 8080 and serving a one-line `/metrics` (`probe_up 1`), labelled `openchoreo.dev/component: e2e-probe`, in the `e2e-a` development cell, created without resources (it must get the LimitRange defaults), plus a NetworkPolicy shaped like OpenChoreo's project-visibility rule for it. Client pods (`wget -T 3`): same cell (answers), the `e2e-a-other` development cell (times out: a project-only endpoint from another project of the same team), an `e2e-b` development cell (times out). A PodMonitor for the probe gives `up == 1` in Prometheus through the observability layer's query recipe (`skip` with a note if that layer is absent). The probe stays Ready throughout. The gateway path into a team cell is proven by the capstone golden path. |
| 5 | `admission-denials`, `delete-guard-allows-marked` | Dry runs: a Project with type `default` in `team-e2e-a` denied; delete of `openchoreo-control-plane` and of an unmarked throwaway `team-e2e-unmarked-<hex>` as the controller denied by `oss-platform-teams-scope-guard`; patch of `default` as the controller denied; delete of the marked `team-e2e-a` as the controller allowed; with the guardrails installed, a plain Deployment in the `payments` production cell denied. |
| 6 | `project-limit`, `component-limit` | Set `e2e-a` `quota.projects: 2` (team project and `e2e-a-other`): a third Project is refused by the quota. Set `quota.components: 1`; create a minimal Component (`deployment/service`, no Workload) in the team project: a second is refused. |
| 7 | `held-with-components` | Drop `e2e-a`: `held: 1 component` for three passes; delete the Component; removed within 30 s. |
| 8 | `team-disappears-30s` | Drop `e2e-b`; access binding and group gone and namespace deletion started within 30 s of publishing; the time to NotFound is printed, measured both from publishing and from the controller's removal Event. |
| 9 | `removal-rate-limited` | Add `e2e-c` and `e2e-d`, then drop both: one removal started per pass, the other `deferred` in between. |
| 10 | `mass-removal-blocked`, `mass-removal-approved` | Add `e2e-e`, `e2e-f`, `e2e-g`, drop all three: `blocked: mass-delete` for three passes; `approve-team-removal` with a wrong hash refused; with the printed hash, removed one per pass. |
| 11 | `source-outage-stop` | Delete `teams-source` for three passes (`stopped: source-unavailable`); publish `{"schemaVersion":1,"teams":[]}` with its correct SHA-256 annotation (`stopped: source-empty`); a snapshot with a wrong hash (`stopped: source-hash-mismatch`); a snapshot with a correct hash and one invalid team (`stopped: source-invalid`, the team named). Nothing removed throughout. |
| 12 | `idp-outage-isolated` | Add `e2e-h`; record ThunderID's replica count and scale it to 0 for two passes, dropping `e2e-h` meanwhile: a namespace deleted by hand is recreated, no group changes, `e2e-h` is `deferred: idp-unavailable` and nothing of it is removed, `idp: unavailable`; scale back; the removal of `e2e-h` then completes. |
| 13 | `single-writer` | `kubectl rollout restart` the controller while polling its pods every 200 ms: never two Running controller pods, and the next pass finishes within 30 s. |
| 14 | `lifecycle-logged`, `seeded-untouched` | The controller log holds `create` and `remove` lines for the throwaway teams; the three seeded namespaces keep their `creationTimestamp`. |

The `finally` block (check id `cleanup`) runs whatever failed: scale ThunderID back to the recorded
replica count first; delete the probe and client pods, their NetworkPolicy, the PodMonitor, the
unmarked throwaway namespace and any Component labelled `oss-platform.dev/e2e=true`; republish the
canonical snapshot; if the only orphans are `e2e-*` teams, approve that snapshot's hash (it never
approves when a non-`e2e-*` team would be removed); and wait until no `e2e-*` namespace, access
binding or group remains, bounded by (orphans + 2) × 10 s plus 120 s for namespace deletion.

Suggested capstone mapping for `add-capstone-demo` (it owns the matrix): `GAP-reconcile` →
`drift-repaired`, `source-outage-stop`, `mass-removal-blocked`, `removal-rate-limited`;
`RUB-T-operator`, `AREA-automation` and `OUT-automation` → `controller-ready`, `action-log`,
`team-appears-30s`, `team-disappears-30s`; `RUB-I-consistency` → `teams-in-sync`,
`groups-in-sync`, `portal-groups`; `OPT-tenancy` → `authz-allow`, `authz-deny`, `cell-isolation`,
`cell-quota`; `AREA-services` → `teams-in-sync`. The course's "team created through the UI" is
covered by the documented team journey (PR in GitHub, `plan-teams`, `apply-teams`, controller log,
namespace in the OpenChoreo API and portal, Group in the portal, `osp team list`, removal) in
`docs/team-tenancy.md`, which `RUB-T-ui` and `AREA-interfaces` can cite next to `portal-groups`.

**Authorisation proof** (`authz-allow`, `authz-deny`): `verify-teams` mints a client-credentials
token for `oss-platform-automation` (secret from `credentials.py get automation-client-secret`, in
memory) and posts two requests to `http://api.openchoreo.localhost:8180/api/v1/authz/evaluates` with
an explicit `subjectContext`
(`{"type":"user","entitlementClaim":"groups","entitlementValues":["team-payments"]}`) for
`component:create` in `team-payments` (expect allow) and in `team-catalogue` (expect deny). The
System client is used for ThunderID management only: its token's audience is ThunderID's own
resource server. Spike 1.7 records both audiences and that the API accepts the automation token
for this call. Fallback: a scripted browser check through the portal tunnel as
`payments-dev@example.org`, recorded in `docs/team-tenancy.md`, with the two checks reported as
`manual`.

### D17. The controller passes the guardrails offline

The live guardrails never evaluate `oss-platform-teams` (it has no environment label), so a live
"no violation" check would prove nothing. Instead `check-teams` runs gator with the
`add-policy-guardrails` template and constraint for `enforce-falco-root-prevention` (non-root, no
privileged containers), a fixture Namespace labelled `openchoreo.dev/environment=production`, and the
rendered `teams-controller` Deployment placed in it, and expects no violation. The CVE
(`enforce-vulnerability-scanning`) and coverage (`enforce-code-coverage-simple`) constraints and
`production-requires-argo-rollouts` describe application releases: they key on scan data and a
`commit-sha` from our own builds, and on the production Rollout model. The controller is platform
infrastructure on an upstream base image pinned by digest, built by no pipeline of ours, so
`docs/team-tenancy.md` records why they do not apply and the namespace stays off every exemption
list.

## Controller design

### Package layout (`platform/team-tenancy/controller/teams_controller/`)

| Module | Responsibility |
| --- | --- |
| `__main__.py` | `argparse` commands: `run` (loop), `once`, `plan --source -`, `render-source --input -`, `validate --input -`, `status` |
| `config.py` | Loads `/etc/teams-controller/controller.json` and the path of the mounted IdP secret |
| `model.py` | `Team` and `Quota` dataclasses, field rules, defaults, canonical JSON and hash |
| `source.py` | Reads the source ConfigMap and returns teams or a typed problem, checked in the D6 order |
| `desired.py` | Pure functions from a team plus reference objects to desired Kubernetes dicts |
| `observe.py` | One complete read of the cluster for a pass, or a `ClusterUnavailable` |
| `plan.py` | Pure: `(teams, observed, idp_state, config, approval) -> Plan` with actions, deferred, held, blocked, and per-team state |
| `kube.py` | In-cluster REST client: service-account token re-read per request, CA bundle, 10 s timeouts, get, list (label selector, paging), server-side apply, JSON merge patch, delete (`propagationPolicy: Background`), core/v1 Events |
| `idp.py` | ThunderID adapter (credential file re-read, token cache, paging, typed errors) |
| `report.py` | Status ConfigMap, Events, the action log, metrics registry, `/healthz` and `/metrics` on `:8080` (`http.server.ThreadingHTTPServer` in a daemon thread) |

### One pass

1. Read the snapshot (D6 order). On any problem: record `stopped: source-<problem>`, emit a warning
   Event on the source ConfigMap, log it, write status, end the pass.
2. Read the reference pipeline and environments from `default`; on failure
   `stopped: reference-missing`.
3. Observe: all namespaces with prefix `team-`; per managed or desired namespace its
   Environments, DeploymentPipelines, Projects, ProjectReleaseBindings, ResourceQuotas and
   Component count; ClusterAuthzRoleBindings with prefix `team-`. Any failed list makes the pass
   `partial`: desired objects are still applied, removals are skipped.
4. Observe ThunderID: managed and same-named groups, their user members, and user ids for every
   listed member. Any failure sets `idp: unavailable` for this pass (no IdP writes, removals
   deferred).
5. Plan (pure) and apply desired objects per team in dependency order: namespace,
   `team-objects` quota, environments, pipeline, team project, bindings, access binding, then the
   group (create, adopt, description, add and remove members). A team namespace that is
   Terminating is skipped with state `terminating` until it is gone, then recreated.
6. Start at most one removal (D6) if steps 3 and 4 were complete.
7. Write `teams-status`, emit Events and action-log lines for every create, change, adoption,
   removal, deferral, hold, block and stop, update metrics, and record the pass end time for
   `/healthz`. These writes are the controller's own bookkeeping and are not team objects.

**Action log.** One line per action on standard output, as space-separated `key=value` pairs
(values with spaces quoted), for example
`ts=2026-12-01T10:00:00Z action=create kind=Namespace name=team-payments team=payments` or
`action=hold team=catalogue reason=components count=1`. Actions: `create`, `change`, `adopt`,
`remove`, `defer`, `hold`, `block`, `stop`. Each pass ends with
`action=pass outcome=<outcome> durationMs=<n> hash=<sha256>`. `kubectl logs deploy/teams-controller`
is the operator's view, and the M8 demo's "operator logs" step points at it.

Configuration (`platform/team-tenancy/config/controller.json`, mounted from the ConfigMap
`teams-controller-config`):

```json
{
  "intervalSeconds": 10,
  "fieldManager": "oss-platform-teams",
  "namespacePrefix": "team-",
  "source": {"namespace": "oss-platform-teams", "configMap": "teams-source", "key": "teams.json"},
  "status": {"configMap": "teams-status"},
  "reference": {"namespace": "default", "pipeline": "default"},
  "projectType": "team-project",
  "access": {"claim": "groups", "namespaceRole": "developer", "clusterRole": "cluster-reader"},
  "guards": {"maxRemovalsPerPass": 1, "massRemovalThreshold": 2, "allowEmptySource": false},
  "idp": {
    "baseUrl": "http://thunder-service.thunder.svc.cluster.local:8090",
    "clientId": "openchoreo-system-app",
    "clientSecretFile": "/etc/teams-controller/idp/client-secret",
    "tokenResource": "http://thunder.openchoreo.localhost:8180/mcp",
    "ouPath": "default",
    "timeoutSeconds": 10
  }
}
```

Status (`teams-status`, key `status.json`):

```json
{"pass":{"finishedAt":"2026-12-01T10:00:00Z","durationMs":640,"outcome":"converged"},
 "source":{"hash":"<sha256>","teams":3},
 "idp":"ok",
 "teams":{"payments":{"state":"ready","namespace":"team-payments","projects":["payments"],
   "cells":{"development":"dp-team-payments-payments-development-1a2b3c4d"},
   "missingMembers":[],"errors":[]}},
 "removals":{"removed":[],"deferred":[],"held":[],"blocked":null}}
```

The status records no git revision: the server's copy of the tree has none, and `teams-in-sync`
covers the question it would answer.

Outcomes: `converged`, `applied`, `partial`, `stopped: source-unavailable|source-unreadable|
source-hash-mismatch|source-invalid|source-empty|reference-missing`. Team states: `ready`,
`progressing`, `terminating`, `project-type-mismatch`, `held`, `deferred`, `blocked`, `removing`.
Metrics: `teams_passes_total{outcome}`, `teams_actions_total{kind,action}`,
`teams_errors_total{target}`, `teams_desired`, `teams_managed`, `teams_removals_deferred`,
`teams_removals_held`, `teams_removals_blocked`, `teams_idp_up`,
`teams_last_pass_finished_timestamp_seconds`.

## Manifests (`platform/team-tenancy/`)

| File | Content |
| --- | --- |
| `kustomization.yaml` | Resources below; `configMapGenerator` for `teams-controller-code` (every module listed; a unit test fails if one is missing) and `teams-controller-config`; common label `app.kubernetes.io/part-of: oss-platform` |
| `namespace.yaml` | `oss-platform-teams` (no environment label, so the guardrails do not police it) |
| `rbac.yaml` | ServiceAccount `teams-controller`; ClusterRole `oss-platform-teams-controller`; Role `teams-controller` in `oss-platform-teams`; bindings |
| `admission.yaml` | ValidatingAdmissionPolicies `oss-platform-teams-scope-guard` and `oss-platform-teams-project-type` with their bindings (`validationActions: [Deny]`) |
| `cluster-agent-rbac.yaml` | ClusterRole `oss-platform:cluster-agent-quotas` and its ClusterRoleBinding to `openchoreo-data-plane/cluster-agent-dataplane` (D7) |
| `cluster-project-type.yaml` | `team-project` (D7) |
| `controller.yaml` | Deployment `teams-controller` (replicas 1, `strategy: Recreate`, image name `teams-controller` replaced at install time, `automountServiceAccountToken: true`, security context: `runAsNonRoot`, `runAsUser/runAsGroup/fsGroup 65534`, `readOnlyRootFilesystem`, `allowPrivilegeEscalation: false`, `capabilities.drop [ALL]`, `seccompProfile RuntimeDefault`; resources 20m/64Mi requests, 200m/128Mi limits; `emptyDir` on `/tmp`; `HOME=/tmp`; Secret `teams-controller-idp` mounted read-only at `/etc/teams-controller/idp`; liveness and readiness `GET /healthz :8080`, period 10 s, failure threshold 3); Service `teams-controller` port 8080 `http-metrics` |
| `network-policy.yaml` | Ingress to the controller on 8080 only from the platform Prometheus pods in `openchoreo-observability-plane` (the peer of `allow-prometheus-scrape`) |
| `monitoring/` | ServiceMonitor `teams-controller` (applied only when `servicemonitors.monitoring.coreos.com` exists) |
| `demo-users.yaml` | The three demo users: username, given name, family name, Secret key |

ClusterRole `oss-platform-teams-controller`:

| API group | Resources | Verbs |
| --- | --- | --- |
| `""` | `namespaces` | get, list, watch, create, patch, delete |
| `""` | `resourcequotas` | get, list, create, patch |
| `openchoreo.dev` | `environments`, `deploymentpipelines`, `projects`, `projectreleasebindings` | get, list, watch, create, patch (`delete` on `projectreleasebindings` only if spike 1.5 selects the bindings-first teardown) |
| `openchoreo.dev` | `components` | get, list |
| `openchoreo.dev` | `clusterauthzrolebindings` | get, list, watch, create, patch, delete |

Role `teams-controller` in `oss-platform-teams`: `configmaps` get, list, watch; `configmaps`
create; `configmaps` patch and update with `resourceNames: [teams-status]`; `events` create and
patch (the controller records Events only in its own namespace, so a cluster-wide grant would only
let its token forge Events elsewhere). No access to Secrets
(the IdP credential arrives as a mounted volume), pods, `pods/exec`, workloads or any other
resource. The admission scope guard (D6) narrows the cluster-wide verbs to `team-*` names and
namespaces.

## Recipes (`just/team-tenancy.just`, imported by the root `justfile`)

Each server recipe follows the bootstrap shape: its entry script is
`scripts/team-tenancy/<recipe>.sh`, which `scripts/on-server.sh` finds by convention.

| Recipe | Where | What it does |
| --- | --- | --- |
| `check-teams` | check | `validate-teams`, `test-team-model`, ruff and mypy over `platform/team-tenancy/controller` and `scripts/team-tenancy`, `kustomize build platform/team-tenancy` with the offline manifest tests, and the gator case (D17); added to `just check` |
| `validate-teams` | check | yq + `teams_controller validate`, file-name, extension and duplicate checks, `check-jsonschema` |
| `test-team-model` | check | `tools/.venv/bin/python -m unittest discover -s tests/team-tenancy -t .` and the BATS tests for the scripts |
| `install-team-tenancy` | server | `require_cluster`; apply `namespace.yaml`; `credentials.py ensure` (D10); `kustomize build platform/team-tenancy`, substitute `TEAMS_CONTROLLER_IMAGE` with yq, `kubectl apply --server-side --field-manager=oss-platform-team-tenancy -f -` (agent RBAC before the project type); apply `monitoring/` if the CRD exists; `rollout status`; delete `teams-controller-code-*` ConfigMaps not referenced by the Deployment |
| `uninstall-team-tenancy [remove-teams]` | server | Deletes the controller Deployment first (reconciliation stops), then its Service, monitor, ConfigMaps, RBAC and the scope guard `oss-platform-teams-scope-guard`. Keeps every team with what fences it: the ClusterProjectType, the agent quota role (team projects still render through them) and the admission policy `oss-platform-teams-project-type` (without it a project of another type could be created in a team namespace, and types are immutable). With the argument `remove-teams` it then removes the managed teams (refusing while any has Components): access bindings, groups, namespaces and, once every team namespace is gone, the project-type policy, the type and the agent role; a namespace still terminating after the wait fails the recipe, naming it, with those three kept for a re-run |
| `apply-teams` | server | Render and validate (standard library only); refuse an empty set; publish `teams-source` with its hash, clearing any approval when the published hash changes; wait up to 60 s until `teams-status` reports the hash; print per-team states and, when blocked, the `approve-team-removal` command to run |
| `approve-team-removal HASH` | server | Refuse unless `HASH` equals the published snapshot hash; print the teams the approval will remove; set `oss-platform.dev/approve-mass-removal=HASH` on `teams-source` |
| `plan-teams` | server | Render, then `kubectl exec -i deploy/teams-controller -- python -B -m teams_controller plan --source -` (no shell, no TTY); prints the snapshot hash |
| `show-team-status` | server | `kubectl exec deploy/teams-controller -- python -B -m teams_controller status` (status, age of the last pass, IdP state, hash) |
| `create-demo-users` | server | `ensure_secret oss-platform-teams team-demo-users <key>=@random …`; create each missing user with `POST /users/tree/default` (type `openchoreo-user`) through the gateway URL, reading the password from the Secret in memory |
| `show-demo-password USER` | server | Print one demo user's password, on request only |
| `seed-teams` | server | `install-team-tenancy`, `create-demo-users`, `apply-teams`; the bring-up recipe calls it last |
| `verify-teams` | server | Read-only live checks with stable ids (D16) |
| `test-team-tenancy` | server | Throwaway-team proofs with stable ids (D16); always restores in a `finally` |

Approval is an argument, not an environment variable, because delegation carries only arguments to
the server. Binding it to the published hash that `apply-teams` and `show-team-status` print ties
consent to the exact snapshot the operator reviewed with `plan-teams` and then published; for a
snapshot that is not published yet, `plan-teams` says to publish it first instead of printing an
approve command.

`plan-teams` output uses `osp`'s plan symbols: `+` create, `!` change, `-` remove, and `=` for a
deferral, hold or block with its reason.

## Versions (`versions.env`)

| Key | Value |
| --- | --- |
| `TEAMS_CONTROLLER_IMAGE` | `docker.io/library/python:3.14.10-slim-trixie@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604` |
| `TEAMS_PROBE_IMAGE` | `docker.io/library/busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec` |
| `TOOLS_SERVER` | gains `yq` (and `kustomize` if `add-progressive-delivery` has not added it) |

Reused, not re-pinned: `YQ_VERSION=4.54.3` and `YQ_SHA256_LINUX_AMD64` (bootstrap),
`KUSTOMIZE_VERSION=5.8.3` (progressive delivery), `GATEKEEPER_VERSION` for gator (foundation),
`OPENCHOREO_VERSION=1.3.3` (foundation) and the ThunderID chart 1.0.1 (core), `check-jsonschema` 0.40.0 and
bats-core 1.14.0 (bootstrap). Added to `tools/pyproject.toml` with exact pins and `uv.lock` hashes:
ruff 0.17.6 and mypy 2.4.1. This change is the first to need them, so it owns these pins;
`add-osp-cli` pins the same versions in its `cli/` dev group and `add-capstone-demo` reuses `tools/`,
so the repository keeps one Python toolchain.

## Risks / Trade-offs

- [OpenChoreo's finalizer chain (Environment waits for bindings, bindings requeue every 5 s,
  RenderedReleases remove cells through the agent, the namespace controller re-checks about every
  8 s) may take longer than 30 s to make a team namespace NotFound] → The requirement already
  defines disappearance as access binding and group removed and namespace deletion started within
  30 s, with the time to NotFound measured from publishing and from the removal Event. Spike 1.5
  measures it on an empty team three times. If NotFound takes over 30 s, the controller can tear
  down bindings first (then the ClusterRole gains `delete` on `projectreleasebindings` and the scope
  guard covers bindings in `team-*` namespaces); if it is still over 30 s, the measured times are
  recorded as a capstone deviation in row `AREA-4` of `docs/capstone.md`, not only in this spec.
- [k3s's embedded network policy controller may not be active, or may drop kubelet probes under
  default deny] → Spike 1.4 proves enforcement and probe behaviour. Fallback for probes: an
  `ipBlock` for the node network; fallback for enforcement: record the gap, keep the policies (they
  become active with any enforcing CNI) and report `cell-isolation` as a known deviation.
- [`oc_merge` with a CEL map literal, or `metadata` inside `validations`, may not evaluate as
  expected] → Spike 1.3 renders the type. Fallbacks: a template label map that lists the team label
  first and every OpenChoreo label from `metadata.labels` after it, and the controller restoring
  `team` every pass instead of the validation.
- [The agent role grants quota writes in every namespace] → It mirrors the agent's existing
  cluster-wide rights (which already include Secrets and RBAC objects) and adds no new principal.
- [A developer edits a binding's quota through the API] → Restored within one pass (D5); for up to
  10 s the cell may render a larger quota. Accepted.
- [ThunderID API details (token `resource`, tree endpoints, user password attribute) differ
  from the published spec] → Spike 1.6 exercises every call with `curl`; fallbacks: look up the
  OU id via `/organization-units` and use the id-based endpoints; set passwords through
  `/users/{id}/update-credentials`.
- [The portal does not sync ThunderID groups] → Confirmed by spike 1.9: `portal-groups` reports
  `skip` with the reason, the gap is recorded in `docs/team-tenancy.md` and the retrospective, and
  `add-openchoreo-core` is not changed (D15).
- [Code delivered in a ConfigMap is unusual] → It is reviewed like any code, is far below the
  1 MiB limit (about 60 KB), changes roll the Deployment through the name hash, and a unit test
  keeps the generator list complete. Trade-off accepted to avoid a build and registry path the
  foundation rules out.
- [Polling every 10 s costs API calls] → About 40 reads per pass at three teams and no writes
  when converged; fine for one node. A watch-based design is the upgrade path if teams grow.
- [Single replica, no leader election] → `strategy: Recreate` prevents overlap; while the pod
  restarts, nothing reconciles and nothing is deleted. `/healthz` and `show-team-status` show the
  age of the last pass.
- [The per-cell quota is not a team-wide total] → `quota.projects` caps the number of projects, so
  the per-environment ceiling is `projects` × the per-cell quota, stated in the team file docs.
  Defaults leave room for a four-replica Rollout plus its canary in one cell.
- [The reference namespace drives every team] → Intended (one definition). An accidental edit
  in `default` spreads to teams within a pass; it is visible in `plan-teams` and in git, since
  the reference objects are applied from `add-openchoreo-core` manifests.
- [Pins advanced by the controller would override a hand-made pin on a team project] →
  Documented in `docs/team-tenancy.md`: team project releases are platform-owned.
- [`kubectl exec` for `plan-teams` and `show-team-status` could look like an interactive shell to
  runtime security] → The commands run Python directly, with `-i` only for `plan` and never `-t`;
  the live check confirms no runtime alert.
- [Seeded demo users are lab identities] → Passwords are generated per cluster into a Secret,
  printed only by `show-demo-password`, and the users have no rights beyond their team.

## Migration Plan

New capability; nothing to migrate. Rollout on a cluster with OpenChoreo installed:
`just seed-teams` (install, demo users, publish). The bring-up recipe calls it after the other
layers. Updating the controller is `just install-team-tenancy` from the new commit.

Rollback: `just install-team-tenancy` from the previous commit. `just uninstall-team-tenancy`
stops reconciliation and leaves every team in place, which is the safe default;
`just uninstall-team-tenancy remove-teams` also removes the managed teams. Removing individual
teams is done by removing their files and publishing (with `approve-team-removal` for more than
two). Destroying the cluster with the foundation's teardown removes everything.

## Open Questions

- Whether teams should later get per-environment quota overrides. The binding already carries
  per-environment values, so this would be an additive field in the team file.
- Whether a MutatingAdmissionPolicy should default a missing project type to `team-project` in
  team namespaces, so portal-created projects succeed instead of being refused. Decided after spike
  1.8 shows what the portal sends.

## Spike outcomes and implementation notes

Recorded in full in `docs/team-tenancy.md` ("Spike results"). The decisions above already state
what was built; this section is the changelog of what the spikes and the review changed:

- **Scripts** live in `scripts/team-tenancy/<recipe>.sh`, the repository's convention
  (`repository-workflow` spec, AGENTS.md), not `scripts/<recipe>.sh`.
- **Credentials** (spike 1.2): the derived entry in `credentials.json` works (`credentials.py
  ensure` creates the namespace). The System application accepts only `client_secret_post`.
  Because `credentials.py` applies that namespace with the field manager `oss-platform`, the team
  layer applies its own objects with the field manager `oss-platform-team-tenancy`, so neither
  strips the other's labels.
- **Project type** (spike 1.3): no fallback needed. A foreign `environmentConfigs` key is accepted
  by OpenChoreo despite `additionalProperties: false`, so the controller's exact comparison (D5)
  is what removes it.
- **Isolation** (spike 1.4): k3s's policy controller refuses blocked connections at once rather
  than dropping them, so the isolation scenarios accept "refused or timed out". A busybox probe
  needs `fallbackScrapeProtocol: PrometheusText0.0.4` on its PodMonitor.
- **Tamper proof** (D16 step 2): with the guardrails installed, the cell-labels guardrail
  (`protect-cell-environment-labels`, `add-policy-guardrails`) refuses the
  `namespaceLabels: {openchoreo.dev/environment: …}` edit at admission; the step records that
  denial and tampers with a non-protected foreign key (`namespaceLabels: {e2e-foreign: x}`) and
  `cpu: "64"` instead.
- **Authorisation** (spike 1.7): `POST /api/v1/authz/evaluates` takes snake_case fields
  (`subject_context`, `entitlement_claim`, `entitlement_values`) and the automation token, so
  `authz-allow` and `authz-deny` are automated.
- **Portal groups** (spike 1.9): the portal module cannot sync ThunderID 1.0.1 groups (no URL in
  the v1.3.3 chart, a static token only, no members in the group list), so no correction is made to
  `add-openchoreo-core`, `portal-groups` reports SKIP and the "Portal team groups" requirement
  states the gap.
- **Controller package**: the pass executor is its own module, `reconcile.py`; the configuration
  and the IdP secret arrive in one read-only projected volume at the paths of D10; the namespace
  is labelled for the `restricted` Pod Security level. Events are recorded in
  `oss-platform-teams` on the `teams-source` ConfigMap; hold, deferral, block and stop Events are
  emitted when such a state starts or changes, while the action log repeats them every pass.
- **Approvals**: `apply-teams` clears any removal approval whenever it publishes a snapshot other
  than the published one, not only an approval whose hash differs from the new snapshot's. The
  live proof found the gap: an old approval of the canonical snapshot re-approved a later mass
  removal back to that same content.
- **Live proof**: the design's steps 13 and 14 run as one step, with the log and seeded checks
  before the restart (a restart starts a new log). `test-team-model` discovers the unit tests
  without `-t .`, because `tests/team-tenancy` is not an importable package name.
