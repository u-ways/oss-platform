# team-tenancy Specification

## Purpose

Each team has one versioned declaration. The portal view and CLI share a workstation
API for requests and live status. Operators publish the reviewed folder from updated
`main` with `just apply-teams`. ADR 017 limits the lab exception to Demo Orbit and
its removal. The controller reconciles each team's namespace, environments, projects,
access binding, identity-provider group, quotas and default-deny ingress.

## Requirements

### Requirement: One file per team

The repository SHALL define every team in exactly one file `teams/<name>.yaml` with the flat
fields `name`, `displayName`, `codeowners` (bare GitHub handles, without `@`), optional
`description`, optional `members` (identity-provider usernames) and optional `quota` (`cpu`,
`memory` and `pods` per cell, `projects` and `components` per team). The `name` MUST equal the file
name without `.yaml`. Unknown fields MUST be rejected.

#### Scenario: A complete team file is accepted

- **WHEN** `teams/payments.yaml` contains `name: payments`, `displayName: Payments`,
  `codeowners: [u-ways]`, two distinct member usernames and
  `quota: {cpu: "4", memory: 8Gi, pods: 40, projects: 10, components: 20}`
- **THEN** `just validate-teams` exits 0 and lists `payments` as valid

#### Scenario: A minimal team file gets the default quota

- **WHEN** a team file contains only `name`, `displayName` and `codeowners`
- **THEN** validation succeeds and the team's effective quota is `cpu "8"`, `memory 16Gi`,
  `pods 60`, `projects 10` and `components 20`

#### Scenario: The name does not match the file name

- **WHEN** `teams/payments.yaml` contains `name: billing`
- **THEN** `just validate-teams` exits non-zero and reports the file, the field `name` and the
  expected value `payments`

#### Scenario: An unknown field is rejected

- **WHEN** a team file contains the field `owner`
- **THEN** `just validate-teams` exits non-zero and names the unknown field

### Requirement: Team field rules

A team `name` SHALL be 2 to 24 characters of lowercase letters, digits and single hyphens,
starting with a letter and ending with a letter or digit. `displayName` SHALL be 1 to 64
characters. `codeowners` MUST hold 1 to 10 unique GitHub handles without `@` and members MUST be
unique. `cpu` MUST be cores or millicores, `memory` whole `Mi` or `Gi`, `pods` 1 to 200,
`projects` 1 to 50 and `components` 1 to 100.

#### Scenario: An invalid name is rejected

- **WHEN** a team file uses the name `Payments_Team` or `a` or `pay--ments`
- **THEN** validation fails with a message that quotes the name rule

#### Scenario: A duplicated member is rejected

- **WHEN** a team lists the same username twice
- **THEN** validation fails and names the duplicated username

#### Scenario: A team without a valid code owner is rejected

- **WHEN** a team file has no `codeowners`, or lists `-bad-handle-` or `@u-ways`
- **THEN** validation fails and names the `codeowners` field and the GitHub handle rule

#### Scenario: An invalid quota is rejected

- **WHEN** a team sets `quota.memory: 8GB`, `quota.pods: 0` or `quota.projects: 51`
- **THEN** validation fails and names the quota field and the accepted range or format

### Requirement: Team files are checked on every change

`just check` SHALL validate every `teams/*.yaml` file against both the published JSON Schema
(`teams/team.schema.json`) and the controller's own team model, and SHALL fail when either rejects
a file, when two files declare the same name, or when `teams/` holds a `*.yml` file or a YAML file
in a subfolder. Validation MUST accept a folder with no team files; only publishing refuses one.

#### Scenario: An invalid team file fails the check

- **WHEN** a pull request adds a team file with an invalid quota
- **THEN** `just check` fails in CI and the error names the file and field

#### Scenario: A mistyped extension is not ignored

- **WHEN** `teams/billing.yml` is added
- **THEN** `just validate-teams` exits non-zero and says team files must end in `.yaml`

#### Scenario: Schema and model agree

- **WHEN** the shared valid and invalid team examples are validated
- **THEN** the JSON Schema and the controller model accept and reject exactly the same examples

#### Scenario: The server validates without the check toolchain

- **WHEN** `just apply-teams` or `just plan-teams` runs on the server
- **THEN** it validates with the controller model only and never calls `check-jsonschema`

### Requirement: Seeded teams

The repository SHALL ship at least three team files, `platform`, `payments` and `catalogue`, so a
fresh cluster has at least three teams with namespaces after `just seed-teams`.

#### Scenario: Three teams exist after seeding

- **WHEN** `just seed-teams` completes on a cluster with OpenChoreo installed
- **THEN** the namespaces `team-platform`, `team-payments` and `team-catalogue` exist and each is
  listed by the OpenChoreo API as a namespace

### Requirement: Derived names

Every name the platform derives from a team SHALL follow one documented contract: namespace
`team-<name>`, pipeline `default` in it, team project `<name>`, group and access binding
`team-<name>`, portal owner `group:default/team-<name>`, label `oss-platform.dev/team=<name>`, and
project type `team-project` for every project in the namespace.

#### Scenario: Names for the payments team

- **WHEN** the team `payments` is reconciled
- **THEN** it has namespace `team-payments`, project `payments`, group `team-payments`, binding
  `team-payments`, and the project carries `backstage.io/owner: group:default/team-payments`

### Requirement: Tool obligations

Tools such as `osp` SHALL read teams through the published schema and derived names. Tools that
register apps SHALL do so as Components in the team project `<name>`, or in a Project of their own
in the team namespace. Tools that create Projects in a team namespace MUST use the type
`team-project` and MUST leave ProjectReleaseBindings to the platform.

#### Scenario: A project created by a tool gets its bindings

- **WHEN** a tool creates a Project `orders-api` of type `team-project` in `team-payments` without
  ProjectReleaseBindings
- **THEN** admission allows it and within 30 s it has one ProjectReleaseBinding per environment
  with the team's per-cell quota

#### Scenario: The contract is documented next to the files

- **WHEN** a developer opens `teams/README.md`
- **THEN** it lists every derived name above with an example, states that `teams/team.schema.json`
  is the contract tools validate against, that `codeowners` entries are bare handles to which tools
  add `@`, that apps register as Components in the team project (any extra Project is a
  `team-project` Project without bindings), and that `validate-teams` belongs to the team layer

#### Scenario: Consumers parse the reference file

- **WHEN** a consumer's tests read `tests/team-tenancy/fixtures/valid/payments.yaml`
- **THEN** the file validates against `teams/team.schema.json` and uses only the documented flat
  fields

### Requirement: Team control-plane namespace

For each team the platform SHALL maintain a namespace `team-<name>` labelled
`openchoreo.dev/control-plane=true`, `app.kubernetes.io/managed-by=oss-platform-teams` and
`oss-platform.dev/team=<name>`, annotated with `oss-platform.dev/team=<name>` and
`openchoreo.dev/display-name=<displayName>`.

#### Scenario: The namespace carries its marks

- **WHEN** the team `payments` has been reconciled
- **THEN** `kubectl get ns team-payments --show-labels` shows the three labels and the namespace
  has both annotations

### Requirement: Team OpenChoreo scaffolding

Each team namespace SHALL contain copies of the platform's reference Environments and
DeploymentPipeline `default` from the `default` namespace (development, staging and production),
a Project `<name>` of the ClusterProjectType `team-project`, and for every Project in the
namespace one ProjectReleaseBinding per environment that carries the team's per-cell quota and
reaches `Ready`.

#### Scenario: A new team can deploy without manual setup

- **WHEN** the team `catalogue` has been reconciled
- **THEN** `kubectl get environment,deploymentpipeline,project,projectreleasebinding -n team-catalogue`
  lists the three environments, the pipeline, the project `catalogue` and three bindings, and
  within 120 s every binding reports `Ready=True` and `ResourcesReady=True` with an existing cell in
  `status.namespace`

#### Scenario: Team environments follow the reference environments

- **WHEN** the reference Environment `staging` in `default` changes its spec
- **THEN** within 30 s the `staging` Environment of every team namespace has the same spec

#### Scenario: Platform changes to the team project type reach every environment

- **WHEN** the ClusterProjectType `team-project` changes and OpenChoreo cuts a new ProjectRelease
- **THEN** within two passes every team binding points at the project's latest release

### Requirement: Team projects use the team project type

The cluster SHALL reject the creation of a Project in a managed team namespace unless it
references the ClusterProjectType `team-project`, with a message that names `team-project` and
points to `osp` or `occ`, so every cell of a team gets the team quota and default-deny ingress.

#### Scenario: A project with the default type is refused

- **WHEN** a Project of the ClusterProjectType `default` is created in `team-payments` with
  `kubectl apply --dry-run=server`
- **THEN** admission denies it with a message that names `team-project`

#### Scenario: Other namespaces are unaffected

- **WHEN** a Project of the ClusterProjectType `default` is created in the `default` namespace
- **THEN** admission allows it

### Requirement: Team quota on cells

Every cell namespace of a team project SHALL carry a ResourceQuota whose `limits.cpu`,
`limits.memory` and `pods` equal the team's per-cell quota (one project in one environment), and a
LimitRange that gives containers without resources default requests and limits. The data-plane
agent MUST hold the permissions to apply both.

#### Scenario: The quota follows the team file

- **WHEN** `teams/payments.yaml` sets `quota.cpu: "2"` and the change is applied
- **THEN** within 60 s the ResourceQuota in each of the team's cell namespaces reports
  `limits.cpu: "2"`

#### Scenario: A container without resources still starts

- **WHEN** a pod without resource requests or limits is created in a team cell
- **THEN** it is admitted with the LimitRange defaults and counts against the quota

#### Scenario: The agent can apply quotas

- **WHEN** `kubectl auth can-i create resourcequotas` and `create limitranges` are asked for the
  data-plane agent's service account in a team cell
- **THEN** both answers are `yes`

### Requirement: Team object limits

Each team namespace SHALL carry a ResourceQuota that limits the number of OpenChoreo Projects to
the team's `quota.projects` (team project included) and the number of Components to
`quota.components`, so a team's per-environment ceiling is `quota.projects` times the per-cell
quota.

#### Scenario: The component limit is enforced

- **WHEN** a team with `quota.components: 1` already has one Component and a second is created
- **THEN** the API server rejects the second Component with a quota-exceeded error

#### Scenario: The project limit is enforced

- **WHEN** a team with `quota.projects: 2` already has two Projects and a third is created
- **THEN** the API server rejects the third Project with a quota-exceeded error

### Requirement: Cell network isolation

Each team cell SHALL deny ingress by default. The project type SHALL add only the
canonical Prometheus allowance. OpenChoreo endpoint visibility governs component and
gateway traffic. Component types MAY add Prometheus-only allowances. Outside the project
type, verification SHALL allow only two grants in development. The two
Payments clients can reach the Platform broker on TCP 4222, and only
Backstage can reach the Payments runner on TCP 8080.

#### Scenario: Another team cannot reach the service

- **WHEN** a pod in a `catalogue` development cell connects to a service in a `payments`
  development cell
- **THEN** the connection fails: it is refused or times out (k3s's policy controller refuses it)

#### Scenario: Another project of the same team cannot reach a project-only endpoint

- **WHEN** a pod in another project's cell of the same team and environment calls an endpoint with
  project visibility
- **THEN** the connection fails: it is refused or times out

#### Scenario: The same project and Prometheus can reach the service

- **WHEN** a pod in the same cell calls the endpoint, and Prometheus scrapes the component pod
- **THEN** the endpoint answers, the scrape target reports `up == 1`, and the pod stays Ready

#### Scenario: The type adds only the two policies

- **WHEN** the `team-project` type is rendered offline
- **THEN** its only NetworkPolicies are `deny-ingress-by-default` and an `allow-prometheus-scrape`
  whose spec equals the observability layer's canonical file

#### Scenario: Check the optional development queue

- **WHEN** the operator checks cell isolation after installing the queue
- **THEN** the exact broker grant in Platform development passes
- **AND** changing its namespace, workload selector, protocol or port fails the check

#### Scenario: Check the optional message runner

- **WHEN** the development runner is installed
- **THEN** only Backstage in the control plane can connect to its private HTTP port
- **AND** an altered peer, extra port, other cell or overlapping ingress fails verification
- **AND** the runner has no external egress grant and cannot reach the shared broker

### Requirement: Cell labels keep the platform contract

Team cell namespaces SHALL keep every standard OpenChoreo label (including
`openchoreo.dev/environment` and `openchoreo.dev/namespace`) with the values OpenChoreo sets, and
add `oss-platform.dev/team=<name>`. No value a team member can set on a binding MUST override a
platform label or name another team.

#### Scenario: A production cell is recognisable

- **WHEN** the `payments` production binding is ready
- **THEN** its cell namespace has `openchoreo.dev/environment=production`,
  `openchoreo.dev/namespace=team-payments` and `oss-platform.dev/team=payments`

#### Scenario: A tampered binding does not relabel the cell

- **WHEN** a team's production binding is edited to add a foreign key (such as
  `namespaceLabels: {cost-centre: x}`) and `cpu: "64"` to its `environmentConfigs`
- **THEN** the cell keeps `openchoreo.dev/environment=production` throughout, and within 30 s the
  binding's `environmentConfigs` are back to the team's values with the foreign key removed

#### Scenario: A protected label override is refused

- **WHEN** a team's production binding is edited to add
  `namespaceLabels: {openchoreo.dev/environment: development}` while the policy guardrails are
  installed
- **THEN** the edit is denied at admission by the cell-labels guardrail, and the cell keeps
  `openchoreo.dev/environment=production`

#### Scenario: Guardrails apply to team production cells

- **WHEN** a plain Deployment is created in the `payments` production cell while the policy
  guardrails are installed
- **THEN** admission is denied by the production-requires-Rollout policy

### Requirement: Team access binding

For each team the platform SHALL maintain a ClusterAuthzRoleBinding `team-<name>` that grants the
group `team-<name>` (JWT claim `groups`) the `developer` role scoped to `team-<name>` and the
`cluster-reader` role cluster-wide, and nothing else.

#### Scenario: A team member may work in their own namespace

- **WHEN** OpenChoreo evaluates `component:create` in `team-payments` for a subject whose
  `groups` claim is `team-payments`
- **THEN** the decision is allow

#### Scenario: A team member may not work in another team's namespace

- **WHEN** OpenChoreo evaluates `component:create` in `team-catalogue` for a subject whose
  `groups` claim is `team-payments` only
- **THEN** the decision is deny

### Requirement: Identity-provider group membership

For each team the platform SHALL maintain a ThunderID group `team-<name>` whose user members are
exactly the team's listed members that exist in ThunderID. Listed usernames that do not exist
MUST be reported and skipped, not treated as an error that stops the pass.

#### Scenario: Members are added and removed

- **WHEN** a member is added to `teams/payments.yaml` and another is removed, and the change is
  applied
- **THEN** within 30 s the ThunderID group `team-payments` contains the new member and no longer
  contains the removed one

#### Scenario: An unknown member is reported

- **WHEN** a team lists a username that does not exist in ThunderID
- **THEN** the other members are still synchronised and the team's status lists the username
  under missing members

### Requirement: Portal team groups

Team projects SHALL carry the portal owner `group:default/team-<name>`. The controller SHALL
publish the default `openchoreo-users` Group and one Group per observed managed team namespace
in `portal-team-groups`. It SHALL publish only group names and required Group fields, without
users or membership data. These entries SHALL grant no access.

#### Scenario: The owner is set for the portal

- **WHEN** the team `payments` has been reconciled and the catalogue has refreshed
- **THEN** its project carries `backstage.io/owner: group:default/team-payments` and that Group exists

#### Scenario: A held team keeps its Group

- **WHEN** the team file is removed but the controller retains the namespace for its Components
- **THEN** its Group remains until the managed namespace disappears

#### Scenario: The portal gap is reported, not hidden

- **WHEN** the portal has no ThunderID catalogue sync and a team owner has no matching Group
- **THEN** `portal-groups` reports FAIL and names the missing Group

### Requirement: Published team snapshot

The cluster SHALL read teams only from a snapshot of all `teams/*.yaml` files that
`just apply-teams` publishes atomically after review, identified by the SHA-256 of its canonical
content. The sole alternative publisher SHALL be the conditional lab operation for the reviewed
addition and removal of `demo-orbit`, only when ADR 017 is accepted.
`just apply-teams` MUST refuse to publish a set that fails validation or is empty.

#### Scenario: Publishing waits for the result

- **WHEN** `just apply-teams` publishes a changed snapshot
- **THEN** it waits until the controller reports that snapshot's hash as observed and prints the
  per-team outcome, failing after 60 s if it is not observed

#### Scenario: An empty folder is not published

- **WHEN** `teams/` contains no team files and `just apply-teams` runs
- **THEN** it exits non-zero without changing the published snapshot

### Requirement: Level-triggered reconciliation

The platform SHALL reconcile teams on a fixed interval of at most 10 s by comparing the published
snapshot with the observed cluster and identity-provider state on every pass, creating what is
missing and restoring every field it owns. A pass over converged state MUST make no create, update
or delete on team-owned objects (namespaces, quotas, environments, pipelines, projects, bindings,
access bindings and groups); the controller's own status ConfigMap, Events, log and metrics are
excluded.

#### Scenario: A second pass is a no-op

- **WHEN** a pass runs immediately after a pass that converged
- **THEN** it performs no create, update or delete on team-owned objects and reports `converged`

### Requirement: A team appears and disappears within 30 seconds

A team added to the published snapshot SHALL have its namespace, team project, access binding and
identity-provider group within 30 s. For a removed team without Components, the platform SHALL
remove its access binding and group and start the deletion of its namespace within 30 s of
publishing, and the time until the namespace is gone MUST be measured and printed.

#### Scenario: End-to-end team lifecycle

- **WHEN** `just test-team-tenancy` publishes a snapshot with an extra throwaway team, waits
  for it, then publishes the snapshot without it
- **THEN** the appearance and the removal are each measured at 30 s or less, and the time until
  the namespace is NotFound is printed, measured from publishing and from the controller's removal
  Event

### Requirement: Drift is repaired

The platform SHALL repair drift on owned objects within 30 s: a deleted team namespace or binding
is recreated, a stripped or edited ownership label is restored, a tampered binding is reset, and a
deleted or edited identity-provider group is recreated or corrected.

#### Scenario: A namespace deleted by hand comes back

- **WHEN** an operator runs `kubectl delete ns team-catalogue` and the deletion completes
- **THEN** `team-catalogue` exists again with its labels and scaffolding within 30 s

#### Scenario: A stripped label is restored

- **WHEN** an operator removes the label `app.kubernetes.io/managed-by` from `team-payments`
- **THEN** the label is back within 30 s

#### Scenario: A deleted group is recreated

- **WHEN** an operator deletes the ThunderID group `team-platform` in the ThunderID console
- **THEN** the group exists again with the listed members within 30 s

### Requirement: Ownership boundaries

For a declared team the controller MUST adopt a same-named namespace and reconcile
its access binding and identity-provider group. It MUST leave unmarked objects of
undeclared teams alone. Removal SHALL require a name starting with `team-` and an
ownership mark. Namespaces and access bindings need the managed-by label or team
annotation. Groups need the platform marker in their description.

#### Scenario: An unmanaged namespace is left alone

- **WHEN** a namespace `team-legacy` without the managed-by label or team annotation exists and no
  team `legacy` is in the snapshot
- **THEN** it is never deleted or modified

#### Scenario: A hand-made namespace for a declared team is adopted

- **WHEN** a namespace `team-payments` exists without labels and the team `payments` is in the
  snapshot
- **THEN** the next pass adds the ownership labels and annotations and the scaffolding

#### Scenario: An existing group matches a declared team

- **WHEN** the published snapshot declares `payments` and the existing group
  `team-payments` carries no ownership marker
- **THEN** the controller adopts the group and reconciles its membership

### Requirement: Orphan detection

A team SHALL count as orphaned when any of its managed namespace, access binding or group exists
and the team is not in the snapshot, so a leftover piece of any kind is found and removed.

#### Scenario: A leftover group is cleaned up

- **WHEN** a managed group `team-old` exists but neither its namespace nor its access binding does,
  and `old` is not in the snapshot
- **THEN** the group is removed by a later pass, subject to the removal guards

### Requirement: Hard stop on an unusable source

When the published snapshot is missing, unreadable, has a hash that does not match its content,
is invalid or contains no teams, a pass SHALL make no create, update or delete in the cluster or
the identity provider, and SHALL record the reason in the status. The checks MUST run in the order
missing, unreadable, hash mismatch, invalid, empty, and the first failure is the reported reason.
Normal passes MUST resume once a usable snapshot is published.

#### Scenario: The snapshot is deleted

- **WHEN** the published snapshot is deleted and three passes run
- **THEN** every team namespace, binding and group still exists, the status reports
  `stopped: source-unavailable` and the controller emits a warning Event

#### Scenario: An empty snapshot is forced past the recipe

- **WHEN** an operator publishes `{"schemaVersion":1,"teams":[]}` directly with `kubectl`,
  annotated with its correct SHA-256
- **THEN** no team is removed and the status reports `stopped: source-empty`

#### Scenario: A snapshot with a wrong hash

- **WHEN** a snapshot is published whose annotation does not match its content
- **THEN** no team is changed and the status reports `stopped: source-hash-mismatch`

#### Scenario: An invalid snapshot

- **WHEN** the snapshot, with a correct hash, contains a team that fails validation
- **THEN** no team is created, updated or removed in that pass and the status reports
  `stopped: source-invalid` naming the invalid team

### Requirement: Rate-limited team removal

A pass SHALL start at most one team removal; the other orphans MUST be deferred to later passes
in name order and reported as deferred.

#### Scenario: Two teams removed at once

- **WHEN** a snapshot removes two teams that have no Components
- **THEN** the first removal starts in one pass, the second in a later pass, and the status lists
  the second as deferred in between

### Requirement: Mass removal needs approval

When a snapshot would remove more than two teams, the platform SHALL remove none of them until the
operator has published it and runs `just approve-team-removal <hash>` with its hash. The approval
MUST be bound to the hash so a later snapshot needs a new approval, and the recipe MUST refuse a
hash that is not the published one.

#### Scenario: Only the published snapshot is offered for approval

- **WHEN** `just plan-teams` plans a snapshot that would remove three teams
- **THEN** it prints the approve command with the hash only if that snapshot is the published one,
  and otherwise says to publish it with `just apply-teams` first; `just apply-teams` and
  `just show-team-status` print the approve command with the published hash

#### Scenario: Three teams disappear from the snapshot

- **WHEN** a snapshot drops three managed teams without approval
- **THEN** none is removed, the status reports `blocked: mass-delete` with the three names and a
  warning Event is emitted

#### Scenario: The removal is approved

- **WHEN** the operator runs `just approve-team-removal` with the published snapshot's hash
- **THEN** the three teams are removed one per pass

#### Scenario: A stale approval is refused

- **WHEN** `just approve-team-removal` runs with a hash that is not the published snapshot's
- **THEN** it exits non-zero and changes nothing

### Requirement: Teams with Components are held

The platform SHALL NOT remove an orphaned team whose namespace still contains Components; it MUST
report the team as held with the Component count until the Components are moved or deleted.

#### Scenario: A team with an app is removed from the snapshot

- **WHEN** a team that owns one Component is removed from the snapshot
- **THEN** its namespace, binding and group remain, the status reports `held: 1 component`, and
  the team is removed on the first pass after the Component is deleted

### Requirement: Identity-provider outages are isolated

When ThunderID cannot be reached or answers with an error, a pass SHALL make no identity-provider
change, SHALL defer every team removal, SHALL still reconcile the Kubernetes objects of teams in
the snapshot, and SHALL report the outage; it MUST NOT treat an unreadable group list as an empty
one.

#### Scenario: ThunderID is down

- **WHEN** ThunderID is scaled to zero for two passes while a team is dropped from the snapshot
- **THEN** no group is created or deleted, a namespace deleted by hand is still recreated, nothing
  of the dropped team is removed, its state is `deferred: idp-unavailable`, and the status reports
  `idp: unavailable`

### Requirement: Admission scope guard

The cluster SHALL reject, for the controller's service account, any CREATE, UPDATE or DELETE of a
namespace or ClusterAuthzRoleBinding whose name does not start with `team-`, any DELETE of one
that carries neither ownership mark, any ClusterAuthzRoleBinding that grants more than the team
access binding shape, and any CREATE or UPDATE of Environments, DeploymentPipelines, Projects,
ProjectReleaseBindings or ResourceQuotas outside a `team-*` namespace.

#### Scenario: The controller identity cannot delete a platform namespace

- **WHEN** `kubectl delete ns openchoreo-control-plane --as=system:serviceaccount:oss-platform-teams:teams-controller --dry-run=server`
  is run
- **THEN** the request is denied with a message naming `oss-platform-teams-scope-guard`

#### Scenario: The controller identity cannot delete an unmarked team namespace

- **WHEN** the same dry-run delete targets an unmarked throwaway namespace `team-e2e-unmarked-<hex>`
- **THEN** it is denied by the same policy, while a dry-run delete of a marked `team-e2e-*`
  namespace is allowed

#### Scenario: The controller identity cannot relabel a system namespace

- **WHEN** the controller identity patches namespace `default` with `--dry-run=server`
- **THEN** the request is denied by the same policy

### Requirement: Least-privilege controller

The controller's service account SHALL be limited to the verbs and resources it needs (namespaces,
the OpenChoreo kinds it manages, resource quotas, events and its own ConfigMaps) and MUST NOT be
able to create workloads or pods, exec into pods, or read Secrets. For ConfigMaps in
`openchoreo-control-plane` it SHALL have only `get` and `patch` on `portal-team-groups`.

#### Scenario: The controller cannot create a Deployment or exec

- **WHEN** `kubectl auth can-i` is asked for `create deployments -n team-payments` and
  `create pods/exec -n oss-platform-teams` as `system:serviceaccount:oss-platform-teams:teams-controller`
- **THEN** both answers are `no`

#### Scenario: Only the portal group file can be maintained

- **WHEN** the controller's ConfigMap permissions are checked in `openchoreo-control-plane`
- **THEN** it can get and patch `portal-team-groups` but cannot create or delete it, list
  ConfigMaps or patch any other ConfigMap

### Requirement: Single writer

The platform SHALL run exactly one controller replica and replace it without overlap, so two
passes never act on the cluster at the same time.

#### Scenario: A controller rollout does not overlap

- **WHEN** the controller is redeployed
- **THEN** the old pod has terminated before the new pod starts its first pass

### Requirement: Observable status

The platform SHALL publish the outcome of every pass (time, observed snapshot hash, outcome, and
per team its state, missing members, and any deferred, blocked or held removal) where
`just show-team-status` reads it, and SHALL emit Kubernetes Events for creations, removals, holds,
blocks and stops.

#### Scenario: Status after seeding

- **WHEN** `just show-team-status` runs after `just seed-teams`
- **THEN** it prints the observed snapshot hash and the three teams with state `ready`

### Requirement: Action log

The controller SHALL write one structured `key=value` log line for every create, change,
adoption, removal, deferral, hold, block and stop, naming the action, the object kind and name or
the team, and the reason where there is one, and one summary line per pass with its outcome.

#### Scenario: The operator log shows a team being created

- **WHEN** a team is added and published, and the operator runs `kubectl logs deploy/teams-controller`
  in `oss-platform-teams`
- **THEN** the log holds `action=create kind=Namespace name=team-<name>` and an
  `action=pass outcome=applied` line for that pass

### Requirement: Controller health and metrics

The controller SHALL answer `/healthz` with HTTP 200 only when its last pass, skipped passes
included, finished within three intervals, SHALL be restarted by a liveness probe on `/healthz`,
and SHALL expose pass, error, deferral and stop counters on `/metrics` in the Prometheus text
format.

#### Scenario: A stuck controller is reported unhealthy

- **WHEN** the reconcile loop stops finishing passes for more than three intervals
- **THEN** `/healthz` returns HTTP 503, and the Deployment's liveness probe targets `/healthz` with
  a 10 s period and a failure threshold of 3

### Requirement: Teams are consistent across interfaces

The platform SHALL keep the set of teams equal across the team files, the published snapshot,
the managed team namespaces, the OpenChoreo API's namespace list, the access bindings and the
identity-provider groups, and `just verify-teams` MUST fail naming any team that is extra or
missing in one of them, or a working tree whose render differs from the published snapshot.

#### Scenario: An unpublished team is caught

- **WHEN** a new team file exists in the synced working tree but has not been published
- **THEN** the `teams-in-sync` check fails, names the team as missing from the snapshot and the
  cluster, and reports that the render hash differs from the published hash

### Requirement: Read-only verification

`just verify-teams` SHALL check the live team tenancy without changing it (controller health,
teams in sync, labels, scaffolding, ready cells, quotas, network policies, access bindings, groups,
portal groups, admission guards and least privilege) and print one PASS, FAIL or SKIP line per
check, exiting non-zero on any failure.

#### Scenario: A healthy platform passes

- **WHEN** `just verify-teams` runs after `just seed-teams`
- **THEN** every check passes (or skips with a stated reason), the exit code is 0, and the
  published snapshot, the labels, annotations and spec of every team-owned object and every
  group's members are the same afterwards

### Requirement: Stable check ids

`just verify-teams` and `just test-team-tenancy` SHALL report every check under a stable id
published in `docs/team-tenancy.md` and, when `VERIFY_ROWS` names a file, SHALL append one JSON row
per check in the capstone runner's row format.

#### Scenario: Rows for the capstone runner

- **WHEN** `VERIFY_ROWS=/tmp/rows.jsonl just verify-teams` runs on the server
- **THEN** the file holds one row per documented `verify-teams` id, including `controller-ready`,
  `teams-in-sync`, `cells-ready`, `cell-quota`, `cell-netpol`, `authz-allow`, `authz-deny`,
  `delete-guard`, `project-type-guard`, `least-privilege` and `controller-hardened`

### Requirement: Plan preview

`just plan-teams` SHALL show, without changing anything, the snapshot hash and the creates,
updates, removals, deferrals, holds and blocks that publishing the current `teams/` folder would
cause.

#### Scenario: Previewing a removal

- **WHEN** a team file is deleted locally and `just plan-teams` runs
- **THEN** it prints a planned removal for that team and the cluster and ThunderID are unchanged

### Requirement: Controller passes the platform guardrails

The controller's workload SHALL run as a non-root user with a read-only root filesystem, no
privilege escalation, all capabilities dropped and the runtime default seccomp profile, from an
upstream image pinned by digest, SHALL pass the non-root guardrail as if it ran in a production
namespace, and its namespace MUST NOT be added to any guardrail exemption list.

#### Scenario: The running controller is hardened

- **WHEN** `just verify-teams` inspects the controller pod
- **THEN** it reports `runAsNonRoot`, a non-zero `runAsUser`, `readOnlyRootFilesystem`,
  `allowPrivilegeEscalation: false`, dropped capabilities and an image reference with a digest

#### Scenario: The non-root guardrail allows the controller offline

- **WHEN** `just check` runs gator with the `enforce-falco-root-prevention` template and constraint
  against the rendered controller Deployment in a fixture namespace labelled
  `openchoreo.dev/environment=production`
- **THEN** gator reports no violation

### Requirement: Demo users for seeded teams

`just create-demo-users` SHALL create, in ThunderID, the demo users the seeded teams list as
members when they do not exist, with passwords generated per cluster and stored only in a
Kubernetes Secret, and MUST leave existing users unchanged.

#### Scenario: Running it twice

- **WHEN** `just create-demo-users` runs twice
- **THEN** the first run creates the missing users and the Secret, the second run changes nothing,
  and no password appears in the repository or the recipe output

### Requirement: Uninstalling keeps teams by default

`just uninstall-team-tenancy` SHALL stop reconciliation and remove the controller, its RBAC and
its scope guard while leaving every team in place with the fences its projects need: the
`team-project` type, the agent's quota role and the project-type admission policy. It MUST remove
managed teams, and then those fences, only when given the argument `remove-teams`.

#### Scenario: Uninstall without the argument

- **WHEN** `just uninstall-team-tenancy` runs on a seeded cluster
- **THEN** the controller Deployment is gone, and `team-platform`, `team-payments` and
  `team-catalogue` with their bindings, access bindings and groups still exist, and a Project of
  type `default` in a team namespace is still refused

#### Scenario: A team namespace does not finish terminating

- **WHEN** `just uninstall-team-tenancy remove-teams` runs and a team namespace still exists after
  the wait
- **THEN** the recipe fails naming that namespace, and the project type, its admission policy and
  the agent's quota role are kept so a re-run can finish

### Requirement: Documented team journey

`docs/team-tenancy.md` SHALL trace one team from the portal link and the shared API through the
file, pull request, `just plan-teams`, `just apply-teams`, controller log, OpenChoreo, Kubernetes,
ThunderID, live and offline `osp team list`, and confirmed removal. It SHALL distinguish the lab
exception, the manual portal observations and the separate portal Group synchronisation gap.

#### Scenario: Every journey step is runnable

- **WHEN** `just check` runs the team documentation test and the docs link check
- **THEN** every recipe the journey names appears in `just --summary`, every linked file exists,
  and each step names the command or portal page that shows its result

### Requirement: Workstation Teams API

`just serve-teams` SHALL serve a loopback Teams view and one API for both clients. Only the
workstation owner through a private local socket or a browser paired by that owner for a
short session SHALL have access. The API MUST check Host, enforce same-origin browser writes
with a session header and JSON, reject unrecognised inputs and keep credentials out of URLs,
command arguments, logs and the synced checkout.

#### Scenario: Pairing grants limited access

- **WHEN** an operator pairs with a single-use code and refreshes `GET /api/teams`
- **THEN** the session can read team status until expiry and the code cannot be reused

#### Scenario: Cross-origin and anonymous requests

- **WHEN** a request lacks authority, has an untrusted Host or Origin, or tries to write with a form
- **THEN** no team data is returned and neither a file nor the source changes

### Requirement: One reviewed team change

`POST /api/teams` SHALL accept only name, display name, bare code owners and preview controls.
`DELETE /api/teams/<name>` MUST require the exact name and revision bound to file, source and
live identity. Serialise writes and recovery. Validate previews and submissions with
`just validate-teams` before editing. Ordinary writes SHALL atomically edit only that declaration
and show Awaiting review, the diff and next action without committing, merging or publishing.

#### Scenario: Preview then create

- **WHEN** a valid new team is previewed and then submitted
- **THEN** preview makes no change, submission creates the one file with defaults, and refreshing
  the other client shows the same outstanding review

#### Scenario: Invalid or occupied creation

- **WHEN** the name is a path, Git ignores the resulting file, the file is a symlink, the set
  fails validation, the request has an unknown field or a same-name file, namespace, access
  binding or group is already present
- **THEN** creation fails without editing or publishing any team

#### Scenario: Unsafe deletion

- **WHEN** the name or revision differs, the team is seeded, has Components or extra projects,
  has foreign or replaced resources, or any required inventory or ownership check is unavailable
- **THEN** deletion fails with a reason before the file or snapshot changes

### Requirement: Restricted lab publication

After ADR 017 acceptance, an explicit session in a dedicated clean worktree at the reviewed
revision SHALL publish only the reviewed `demo-orbit` addition and its own unchanged empty team's
removal. One locked server operation MUST check target, non-empty source, candidate, hashes,
exact diff, complete inventory, ownership and plan before a conditional version update.
Reject pending approval and unrelated actions. Only the guarded controller reconciles.

#### Scenario: Stale candidate or wrong target

- **WHEN** the target, source identity, version, candidate, plan or lab session changes under a request
- **THEN** the guarded operation refuses publication and never force-applies an old snapshot

#### Scenario: Lost reply or interrupted operation

- **WHEN** the owner retries the same request or restarts during an operation
- **THEN** the API compares its private record with current files, hashes, session and identities,
  returns the observed outcome without duplicating work, and stops on ambiguity
- **AND** only a proven unpublished edit belonging to the request can be undone

### Requirement: Observed team lifecycle

Both clients SHALL show phase and reason from the validated snapshot, recent matching pass
and fresh inventory. Unavailable source MUST fail. Ready requires the labelled managed namespace,
project, access, group and three environment cells with Ready and ResourcesReady bindings.
Keep deletion visible until all resources and recorded cells are gone. The lab MUST see a new
pass after each publication even when the initial hash returns.

#### Scenario: Hash observed before readiness

- **WHEN** the hash matches but a binding or cell is missing
- **THEN** the team is Reconciling and a held or failed reconciliation shows its reason

#### Scenario: Removal returns to a previous hash

- **WHEN** the initial hash is restored but the matching report predates the removal, the namespace
  is terminating or a recorded cell still exists
- **THEN** the team cannot be reported as deleted

### Requirement: Verify portal owner links

The `portal-groups` check in `just verify-teams` SHALL read the portal catalogue without
changing it, require the default Group and the exact set of team Groups, and fail on any
unresolved team owner. An unreadable catalogue SHALL fail the check. It MUST never skip.

#### Scenario: Verify the processed catalogue

- **WHEN** the catalogue contains the default Group and exactly the managed team Groups and
  every team owner resolves
- **THEN** `portal-groups` reports PASS

#### Scenario: Missing or stale catalogue data

- **WHEN** the catalogue cannot be read, a required Group is missing, a stale team Group remains
  or a System, Component or API references a missing team owner
- **THEN** `portal-groups` reports FAIL with the reason and verification exits non-zero
