# Team tenancy

Each team has [one declaration](../teams/README.md). The [portal view and CLI](#team-journey)
prepare it for review. After merge, `just apply-teams` publishes the whole folder as one
snapshot. Every ten seconds the [teams controller](adr/013-reconcile-teams-with-a-small-in-cluster-controller.md)
reconciles that snapshot with OpenChoreo, Kubernetes and ThunderID.
[ADR 017](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md) limits the
exception to the reviewed lab team and its removal.

| Path | Holds |
| --- | --- |
| [`teams/`](../teams/) | one `<name>.yaml` per team, [`team.schema.json`](../teams/team.schema.json) (the public contract) and the README |
| [`platform/team-tenancy/controller/teams_controller/`](../platform/team-tenancy/controller/teams_controller/) | the controller: model, source checks, desired objects, observation, planning, the Kubernetes and ThunderID adapters, reporting |
| [`platform/team-tenancy/`](../platform/team-tenancy/) | namespace, RBAC, admission policies, the agent quota role, the `team-project` type, the Deployment, its network policy and configuration, the ServiceMonitor and the demo users |
| [`scripts/team-tenancy/`](../scripts/team-tenancy/) | the workstation [view](../scripts/team-tenancy/view/) and [API](../scripts/team-tenancy/serve_teams.py), [file changes](../scripts/team-tenancy/team_changes.py), [live inventory](../scripts/team-tenancy/team_state.py), publication and verification recipes |
| [`tests/team-tenancy/`](../tests/team-tenancy/) | unit tests with fake Kubernetes and ThunderID servers, golden files, the shared valid and invalid team examples, the recorded ThunderID calls, and bats tests per script |
| `versions.env` (`# --- team-tenancy ---`) | the controller image (upstream Python, by digest) and the probe image of the live proof |

## How a team becomes tenancy

| For team `payments` | Object | Made by |
| --- | --- | --- |
| Namespace | `team-payments`, labelled `openchoreo.dev/control-plane=true`, `app.kubernetes.io/managed-by=oss-platform-teams` and `oss-platform.dev/team=payments` | the controller |
| Object limits | ResourceQuota `team-objects`: `count/projects.openchoreo.dev` and `count/components.openchoreo.dev` | the controller |
| Environments and pipeline | copies of the reference Environments and DeploymentPipeline `default` in `default` | the controller |
| Team project | Project `payments`, type `team-project`, owner `group:default/team-payments` | the controller |
| Bindings | one ProjectReleaseBinding per project and environment, with `environmentConfigs: {team, cpu, memory, pods}` | the controller, for every project in the namespace |
| Cells | `dp-team-payments-payments-<environment>-<hash>`, with the team label, ResourceQuota `team-quota`, LimitRange `team-limits`, `deny-ingress-by-default` and `allow-prometheus-scrape` | OpenChoreo, from the `team-project` type |
| Access | ClusterAuthzRoleBinding `team-payments`: `developer` in `team-payments`, `cluster-reader` everywhere, for JWT `groups: team-payments` | the controller |
| Membership | ThunderID group `team-payments` with the file's members that exist | the controller |
| Portal owner | Catalogue Group `group:default/team-payments` with no membership data | the controller publishes the name and the portal imports it |

OpenChoreo shortens long segments of a cell's name (`dp-team-catalogu-catalogue-development-…`);
the labels, not the name, carry the namespace and project.

## Recipes

| Recipe | Runs | What it does |
| --- | --- | --- |
| `just validate-teams [dir]` | anywhere, part of `just check` | Validates the team files against the schema and the controller's model; an empty folder is valid |
| `just check-teams` | anywhere, part of `just check` | Team files, unit and bats tests, ruff, mypy (strict), the kustomize render and the offline guardrail case |
| `just test-team-model [unittest\|bats]` | anywhere | The layer's unit tests and bats tests on their own |
| `just install-team-tenancy` | server | Installs or converges the controller, its RBAC, the admission policies, the agent quota role and the `team-project` type |
| `just uninstall-team-tenancy [remove-teams]` | server | Removes the controller, its RBAC and its scope guard; every team stays, still fenced by the `team-project` type, its admission policy and the agent quota role, unless given `remove-teams`, which removes the teams and then those fences (and fails, keeping them, while a team namespace is still terminating) |
| `just serve-teams [--lab CLUSTER_UID]` | workstation | Serves the linked view and the Teams API for one checkout. Ordinary changes await review |
| `just inspect-team-state` | server | Checks the published source, controller pass and live inventory. Prints the target and status as JSON |
| `just publish-team-lab` | server | Internal conditional publisher for the approved rehearsal. The companion supplies the preconditions |
| `just apply-teams` | server | Publishes `teams/` and waits until the controller has observed it |
| `just plan-teams` | server | Previews what publishing `teams/` would change, without changing anything |
| `just approve-team-removal HASH` | server | Approves removing more than two teams, bound to the published snapshot's hash |
| `just show-team-status` | server | The last pass: hash, age, outcome, ThunderID state, each team's state |
| `just create-demo-users` | server | Creates the seeded teams' demo users in ThunderID, passwords generated into a Secret |
| `just show-demo-password USER` | server | Prints one demo user's password, on request |
| `just seed-teams` | server | `install-team-tenancy`, `create-demo-users`, `apply-teams`; `just create-platform` runs it last |
| `just verify-teams` | server | Read-only live checks with stable ids (see [Verification](#verification)) |
| `just test-team-tenancy [--steps N,…]` | server | The live proof with throwaway teams; it always restores the platform |

## Team journey

Both clients use [the same workstation API](../scripts/team-tenancy/serve_teams.py).
Finish one request in a checkout before starting the next. The example below creates
an empty team called `billing` and removes it in a second pull request.

### Open Teams

1. On an existing platform, the operator first [updates the controller and portal](#portal-team-owners)
   in an authorised maintenance window. Start with the
   [workstation tools and logins](osp-cli.md#before-you-begin), a branch based on updated
   `main` and a working server connection. Run `just verify-teams`.
2. Run `just serve-teams` in a private terminal in this checkout. Leave it running.
   The CLI uses an owner-only Unix socket. Run `just run-osp team list --live --format json`
   from the same checkout. An unavailable live source fails the request.
3. With `just open-portal` or the default `just open-tunnels` session running, sign in to
   [OpenChoreo](http://openchoreo.localhost:8180).
   Open **Create → Import to Catalog → Support → Teams**. Leave the import form blank.
   **Support → Teams** also appears on the [catalogue graph](http://openchoreo.localhost:8180/catalog-graph).
   The link opens a separate workstation tab at `http://127.0.0.1:8765/`. **Back to
   OpenChoreo** returns to the portal. Verify the link and return in the browser.
4. Pair with the single-use code within five minutes. The browser session lasts 30 minutes.
   The link confers no access. Never send GitHub or OpenChoreo tokens to the view or
   record the pairing terminal. Restart the companion to pair again. **Teams API response**
   shows the authenticated `GET /api/teams` result with the session identifier omitted.

### Create, observe and remove

1. In **Create team**, enter `billing`, `Billing` and `u-ways`. Preview the diff,
   then submit. Alternatively run
   `just run-osp team create billing --display-name Billing --codeowner u-ways`.
   `POST /api/teams` validates the candidate set with `just validate-teams` and
   prepares `teams/billing.yaml`. Check the diff in the submitting client and
   **Awaiting review** in both. `osp team list` already sees the local file. Choose a name whose file
   Git can track. For example, the credential exclusion for `kubeconfig.yaml` also
   keeps that name out of the server sync.
2. Open a [pull request](../teams/README.md#adding-changing-or-removing-a-team) for
   the one file. After review, green checks and merge, refresh Teams. The operator
   runs `just plan-teams` from a clean, updated `main`. Stop on **Held**, **Failed** or
   an unexpected action. For the single intended creation, run `just apply-teams`
   from that same checkout. The companion never commits or publishes ordinary changes.
3. Compare `hash` in `just run-osp team list --live --format json` with `source.hash`
   in `just show-team-status --json`. The portal shows the first 12 characters.
   `just run-kubectl -n oss-platform-teams logs deployment/teams-controller` shows
   `action=create kind=Namespace name=team-billing team=billing`. **Reconciling**
   includes the wait for a fresh pass, the three cells and Ready release bindings.
4. At **Ready**, `just run-kubectl get ns team-billing --show-labels` shows the
   team and management labels. Check `team-billing`, project `billing` and the
   three environments in OpenChoreo. The ThunderID console shows group `team-billing`.
   The Teams view reads this evidence through the API. After the catalogue refreshes,
   follow the project's owner link to the `team-billing` Group.
5. Start a new branch from updated `main` in the same worktree. With the team still empty,
   choose **Delete**, check `team-billing`, type `billing`, preview and confirm.
   The [CLI](osp-cli.md#request-a-team-change) equivalent is
   `just run-osp team delete billing --confirm billing`. `DELETE /api/teams/billing`
   is bound to the displayed revision. A replacement, members, Components, other
   projects, unexpected resources or incomplete checks block the request. Neither
   client lets you remove the three seeded teams.
6. Review the file removal in its own pull request. After merge, refresh Teams in
   the requesting checkout to recheck the team's identity and eligibility. Stop if
   the refresh fails or the request has changed. Only **Awaiting review** is ready
   for the operator's plan and publication checks in step 2. The full snapshot
   publisher does not repeat these client checks.
7. Look for `action=remove kind=Namespace name=team-billing` in
   the log. **Deleting** includes termination. Wait for the recorded cells, access,
   group and namespace to disappear. Refresh the portal, API and CLI. Check the
   namespace picker and `just verify-teams` for agreement.

### Approved lab and recovery

[ADR 017](adr/017-limit-team-publication-to-one-reviewed-lab-rehearsal.md) limits the
exception to the [exact disposable declaration](../platform/team-tenancy/demo-orbit.yaml)
and its inverse. Follow the [workstation walkthrough](demo-script.md#team-walkthrough)
only with explicit permission for that target. Use `just inspect-team-state` to compare
`target` with the authorised `kube-system` UID. In the clean detached worktree at
reviewed `origin/main`, use `just serve-teams --lab <authorised-UID>`, then
`just run-demo teams`. After verified cleanup, start a fresh session for
`just run-demo teams cli`. Never overlap with another publisher or proof.

A locked server operation compares the target, source UID, version, hashes, live
ownership and controller plan before a conditional update. It cannot approve removal.
A restored hash alone says nothing about deletion. Both clients wait for a new pass
and live absence. A timeout leaves cleanup outstanding.

Keep the checkout and the owner-only record under `~/.local/state/oss-platform/teams/`.
Restart in the same worktree, mode and target. Refresh first. An identical retry reports
the observed result. An interrupted edit can resume if publication had not started and
the original state still matches. For **Held**, **Failed** or an uncertain reply, inspect
`git status`, `just inspect-team-state` and `just show-team-status --json`. Check the
source, namespace UID and recorded cells with the operator. Stop on a mismatch. Never
force publication, approve a bulk removal or restore a stale snapshot to recover one team.

## Operating the layer

### Publishing

For ordinary changes, publish only from a clean, updated `main` after review and merge.
Check `just plan-teams` first. The server receives the entire working tree without git
history and cannot distinguish a merged file from a pending edit. `teams-in-sync`
names missing or extra teams. For edits that keep the same names it reports a
difference between the local and published hashes.

`just apply-teams` validates with the controller's model only (the server has no check toolchain)
and refuses an empty folder. Publishing a snapshot other than the one already published clears any
removal approval, so an approval never outlives the snapshot it was given for, even when a later
snapshot has the same content.

### The guards

The Teams API refuses a new name if its namespace, access binding or group already
exists. For a team already in the published snapshot, the controller can adopt a
same-named namespace or group and reconcile its access binding.

When a team leaves the snapshot, only managed `team-*` resources qualify for removal.
Namespaces and access bindings need the label `app.kubernetes.io/managed-by=oss-platform-teams`
or the annotation `oss-platform.dev/team`. A group's description must start with
`managed-by=oss-platform-teams;`. Any one of these managed resources makes the absent
team an orphan. After the source and reference checks pass, the controller can
continue revoking access for orphans whose namespace is already terminating.
The remaining guards govern the start of a new removal.

1. **Hard stop.** A missing, unreadable, hash-mismatched, invalid or empty snapshot stops the pass
   before any change anywhere (`stopped: source-unavailable`, `source-unreadable`,
   `source-hash-mismatch`, `source-invalid`, `source-empty`), and so does a missing reference
   pipeline or environment (`stopped: reference-missing`).
2. **Incomplete observation.** A failed list defers new removals (`deferred: observation-incomplete`).
3. **ThunderID down.** No group change or new removal (`deferred: idp-unavailable`).
   The controller still reconciles Kubernetes objects for declared teams.
4. **Mass removal.** More than two new candidates block all new removals
   (`blocked: mass-delete`, with a warning Event) until `just approve-team-removal <hash>`
   approves that exact published snapshot.
5. **Components.** A team with Components, or whose Components cannot be counted, is held
   (`held: 1 component`).
6. **Rate limit.** One removal starts per pass, in name order; the rest are `deferred: rate-limit`.

Removal order: the access binding (access ends first), the group, then the namespace; OpenChoreo's
finalizers remove the cells.

### Approving a mass removal

Only a published snapshot can be approved, so the order is:

1. `just plan-teams` previews the rendered snapshot and lists the teams it would block. Until that
   snapshot is published, it says to publish it first rather than printing an approve command.
2. `just apply-teams` publishes it; the controller blocks the removals and `apply-teams` prints the
   published hash with the approve command.
3. `just approve-team-removal <hash>` with the published hash (`just show-team-status` prints it on
   its `hash` and `blocked` lines). It refuses any hash but the published one, prints the teams it
   lets the controller remove, and annotates `teams-source`.

The controller then removes one team per pass. Publishing another snapshot needs a new approval.

### Troubleshooting by outcome

The publication steps below are for operators following [Publishing](#publishing).
During a lab rehearsal or interrupted request, follow [recovery](#approved-lab-and-recovery)
before considering any further publication.

| Outcome or state | Meaning | What to do |
| --- | --- | --- |
| `converged` | The pass took no action | Check each team's state and any removal holds, deferrals or blocks in `just show-team-status` |
| `applied` | The pass changed something | Check the action log and live state for readiness or final absence |
| `partial` | A list or write failed, or the pass ran out of time. Other actions can still succeed | Check team states, `errors` in `just show-team-status --json` and the `action=error` log lines |
| `stopped: source-unavailable` | The controller could not read `teams-source` or its key is missing | Check the error and restore read access. Republish only if the source is missing |
| `stopped: source-unreadable`, `source-hash-mismatch` | The snapshot cannot be decoded or its hash differs | Investigate the change before republishing the reviewed snapshot |
| `stopped: source-invalid` | A team in the snapshot breaks a rule (named in the detail) | Correct the file through review, run `just validate-teams` and publish from updated `main` |
| `stopped: source-empty` | The snapshot lists no team | Publish the real folder with `just apply-teams` |
| `stopped: reference-missing` | The reference pipeline or one of its environments is gone from `default` | `just install-openchoreo defaults` |
| `idp: unavailable` | ThunderID did not answer | Check `just run-kubectl -n thunder get pods`. New removals wait for recovery |
| `terminating` | A still-declared team's namespace is being deleted | Wait for the controller to recreate it after termination |
| `project-type-mismatch` | The controller leaves a project with a different type alone | Inspect the project and its workloads with the operator. Plan a reviewed migration to type `team-project` |
| `held`, `deferred`, `blocked` | A guard holds a removal | See [The guards](#the-guards) |

### Creating projects

`osp` registers each app as a Component in the team project and creates no Projects. A platform
engineer may add a Project to a team namespace with `occ` or `kubectl`, of the ClusterProjectType
`team-project`, without ProjectReleaseBindings: the controller adds one per environment within a
pass. The admission policy `oss-platform-teams-project-type` refuses any other type in a team
namespace, with a message that names `team-project` and points at `osp` and `occ`. The OpenChoreo
API defaults a missing type to `default`, so a create without a type is refused the same way
(HTTP 422 from the API). Project releases of team projects are platform-owned: the controller pins
every binding to the project's latest release, so a hand-made pin is replaced.

### Demo users

`just create-demo-users` creates `platform-dev@example.org`, `payments-dev@example.org` and
`catalogue-dev@example.org` (type `openchoreo-user`) when they do not exist, with passwords
generated per cluster into the Secret `oss-platform-teams/team-demo-users`; it prints no password.
`just show-demo-password payments-dev` prints one. The [team binding](#how-a-team-becomes-tenancy)
grants these lab users developer access in their team and cluster-wide read access.

## Installation and configuration

`just install-team-tenancy` creates the namespace `oss-platform-teams` and derives the
Secret `teams-controller-idp` from the source key `thunder-system-app-client-secret`
in [`credentials.json`](../platform/openchoreo/credentials/credentials.json). It seeds the
portal organisation file if absent, then applies `kustomize build platform/team-tenancy`
with the image name `teams-controller` replaced by `TEAMS_CONTROLLER_IMAGE`. The server-side
field manager is `oss-platform-team-tenancy`. The agent quota role comes before the project
type. The recipe applies the ServiceMonitor when its CRD exists, waits for the rollout and
prunes generated ConfigMaps the Deployment no longer uses. Run it from the new commit to
update the controller.

The configuration is [`platform/team-tenancy/config/controller.json`](../platform/team-tenancy/config/controller.json):
the 10 s interval, a 25 s pass deadline, the source and status ConfigMaps, the reference namespace
and pipeline, the project type, the access roles, the guards (`maxRemovalsPerPass: 1`,
`massRemovalThreshold: 2`, `allowEmptySource: false`) and ThunderID's in-cluster URL.

### Portal team owners

On an existing installation, update the controller first, then mount the organisation
file in the portal. These steps use the current teams without republishing `teams/`.

```bash
just install-team-tenancy
just install-openchoreo control-plane
just verify-teams portal-groups
```

The controller publishes a Group name for every managed team namespace it observes.
A team held for its Components keeps its owner link until its namespace disappears.
ThunderID maintains membership and OpenChoreo enforces access. Catalogue Groups contain
no users and grant no permissions.

`just uninstall-team-tenancy` preserves the published Groups. With `remove-teams`, the
recipe restores the default Group alone once the managed team namespaces have gone.

The portal can take several minutes to pick up a change. If a Group is missing or stale
just after installation or a team change, wait for the catalogue to refresh and repeat
`just verify-teams portal-groups`. The check reads the portal's local SQLite catalogue
in read-only mode. It fails if the catalogue is unreadable or a team owner link is broken.
Use `just verify-teams groups-in-sync authz-allow authz-deny` to check membership and access.

### RBAC

The controller's ClusterRole `oss-platform-teams-controller` holds namespaces (get, list, watch,
create, patch, delete), resourcequotas (get, list, create, patch), the OpenChoreo environments,
pipelines, projects and bindings (get, list, watch, create, patch), components (get, list) and
clusterauthzrolebindings (get, list, watch, create, patch, delete). Its Role in
`oss-platform-teams` reads ConfigMaps, writes only `teams-status`, and creates Events, which the
controller records only there. Its Role in `openchoreo-control-plane` grants only `get` and
`patch` on the `portal-team-groups` ConfigMap. It has no access to Secrets (the IdP credential is a mounted file),
pods, `pods/exec` or workloads. Its network policy lets only the platform Prometheus pods reach the
metrics port.

### Admission policies

Two ValidatingAdmissionPolicies in [`admission.yaml`](../platform/team-tenancy/admission.yaml)
(`failurePolicy: Fail`, `validationActions: [Deny]`):

- `oss-platform-teams-scope-guard`, for the controller's service account only: namespaces and
  access bindings must be named `team-*`, may be deleted only when they carry an ownership mark,
  access bindings may grant only the team shape (`developer` in their own namespace and
  `cluster-reader` without scope, for the group of the same name), and environments, pipelines,
  projects, bindings and quotas may be written only in `team-*` namespaces. Admission enforces
  the name prefix and ownership labels that RBAC cannot express.
- `oss-platform-teams-project-type`, for everyone: a Project in a namespace labelled
  `app.kubernetes.io/managed-by=oss-platform-teams` must use ClusterProjectType `team-project`.

### The team project type

[`cluster-project-type.yaml`](../platform/team-tenancy/cluster-project-type.yaml) renders every cell
with the team label (OpenChoreo's labels are merged last and always win; the only team input is the
typed `team` value, which a validation pins to the project's namespace), a ResourceQuota
(`limits.cpu`, `limits.memory`, `pods`), a LimitRange (default 500m/512Mi, request 50m/128Mi),
`deny-ingress-by-default` and the observability layer's `allow-prometheus-scrape`, verbatim. It adds
no other ingress allowance: traffic between components and from the gateway follows OpenChoreo's
endpoint visibility. Egress stays open.

The optional [receipt queue](queue.md) adds a separate operator-owned grant
in Platform development. Only the two labelled clients in the verified Payments
development cell can reach the broker on TCP 4222. A client also needs its
own certificate. The team project type and access bindings stay unchanged.

### Upstream gap: the agent quota role

OpenChoreo's data-plane agent applies every rendered object with its own ClusterRole, which grants
neither `resourcequotas` nor `limitranges` (v1.3.3, `cluster-agent/clusterrole.yaml`), and the
chart has no value to extend it. [`cluster-agent-rbac.yaml`](../platform/team-tenancy/cluster-agent-rbac.yaml)
adds `oss-platform:cluster-agent-quotas` for the agent's service account. Without it, every team
binding fails with `ResourceApplyFailed` (spike 1.3). It should move upstream.

### Credentials

The controller uses ThunderID's System application (`openchoreo-system-app`, client-credentials,
`scope=system`, resource `http://thunder.openchoreo.localhost:8180/mcp`), which accepts only
`client_secret_post`. Its secret is mounted read-only at `/etc/teams-controller/idp/client-secret`
and read again at every token mint, so a rotated secret is used after the kubelet refreshes the
volume, without a restart; `idp-credentials-current` compares the hashes of the source and the
copy. The System client is full ThunderID administration: its copy is readable by cluster
administrators and by OpenChoreo's data-plane agent (whose upstream role reads Secrets
everywhere). A narrower client is a follow-up in ADR 013.

### Why the controller passes the guardrails offline

The live guardrails never evaluate `oss-platform-teams` (it has no environment label), so a live
"no violation" check would prove nothing. `just check-teams` (`gator`) runs the root-prevention
template and constraint against the rendered controller Deployment in a fixture namespace labelled
`openchoreo.dev/environment=production` and expects no violation, and a root copy of it to be
denied. The CVE and coverage constraints and `production-requires-argo-rollouts` describe
application releases (scan data and a `commit-sha` from our builds, the production Rollout model);
the controller is platform infrastructure on an upstream image pinned by digest that no pipeline
of ours builds, so they do not apply. The namespace is on no exemption list.

## Verification

### `just verify-teams` (read-only)

| Check id | Passes when |
| --- | --- |
| `controller-ready` | the Deployment is available with one replica and `Recreate`, and a pass finished within 30 s with outcome `converged` |
| `controller-hardened` | the pod runs non-root with a read-only root, no privilege escalation, all capabilities dropped and RuntimeDefault seccomp, from the pinned digest, with liveness and readiness on `/healthz` every 10 s, failure threshold 3 |
| `action-log` | the last 60 s of the log hold `action=pass outcome=converged` and every line parses as `key=value` pairs |
| `teams-in-sync` | `teams/*.yaml`, the published snapshot, the managed namespaces, the OpenChoreo API's namespaces, the access bindings and the ThunderID groups list the same teams, and the local render hash equals the published one |
| `namespace-marks` | every team namespace has its labels and annotations |
| `scaffolding` | environments, pipeline, team project, and one binding per project and environment |
| `cells-ready` | every team binding is `Ready` and `ResourcesReady` with an existing cell |
| `cell-labels` | every cell has OpenChoreo's labels with the right values and `oss-platform.dev/team` |
| `cell-quota` | every cell's ResourceQuota equals the team's per-cell quota |
| `cell-limits` | every cell has the LimitRange |
| `cell-netpol` | every cell has `deny-ingress-by-default` and `allow-prometheus-scrape`, plus only component policies, the optional receipt grant in Platform development and the optional Backstage runner policy in Payments development |
| `team-objects-quota` | `team-objects` holds the team's `projects` and `components` limits |
| `agent-quota-rbac` | the data-plane agent may create ResourceQuotas and LimitRanges in a team cell |
| `access-bindings` | every access binding has exactly the team shape |
| `groups-in-sync` | every group's user members are the file's existing members |
| `portal-groups` | the catalogue contains `openchoreo-users` and exactly the [team Groups](#portal-team-owners) matching managed namespaces, and every team owner on a System, Component or API resolves |
| `idp-credentials-current` | the SHA-256 of the System client secret equals that of the controller's copy |
| `authz-allow` | OpenChoreo allows `component:create` in `team-payments` for `groups: team-payments` |
| `authz-deny` | OpenChoreo denies the same in `team-catalogue` |
| `delete-guard` | a server dry-run delete of `openchoreo-control-plane` as the controller is denied by `oss-platform-teams-scope-guard` |
| `scope-guard` | a server dry-run patch of namespace `default` as the controller is denied by the same policy |
| `project-type-guard` | a server dry-run Project of type `default` in `team-payments` is denied with a message naming `team-project` |
| `least-privilege` | the controller may not create deployments or pods, exec into pods, or read Secrets |
| `unchanged` | the snapshot hash, every team-owned object's labels, annotations and spec, and every group's members are the same after the run |

Every wanted check prints a line and writes a row even when the run cannot start: a setup failure
(the render of `teams/`, for example) fails each wanted check with that reason. The before
fingerprint reads ThunderID, so it is taken only when `unchanged` is wanted, and failing to read it
fails `unchanged` alone; the Kubernetes-only checks still answer during a ThunderID outage.

### `just test-team-tenancy` (throwaway teams)

| Step | Check ids | What it proves |
| --- | --- | --- |
| 1 | `team-appears-30s`, `cells-ready-120s`, `project-bindings-30s` | two throwaway teams appear (namespace, project, access binding, group) within 30 s, their cells are ready within 120 s, and a second project gets its three bindings within 30 s |
| 2 | `drift-repaired`, `binding-tamper-reverted` | a deleted namespace, a stripped label, a deleted group and a removed member are each repaired within 30 s; a tampered binding (`cpu: "64"` and a foreign key) is reset within 30 s while the production cell keeps `openchoreo.dev/environment=production`; with the guardrails installed, the protected label override must be denied with `protect-cell-environment-labels` named in the answer (any other refusal fails the check), and without them the detail says it was not tried |
| 3 | `quota-follows` | a changed `quota.cpu` reaches every cell's quota within 60 s |
| 4 | `limitrange-defaults`, `cell-isolation`, `scrape-allowed` | a pod without resources gets the LimitRange defaults; a project-only endpoint answers from its own cell and is refused from another project's cell of the same team and from another team's cell; Prometheus scrapes it (`up == 1`) and it stays Ready |
| 5 | `admission-denials`, `delete-guard-allows-marked` | a Project of type `default`, deleting `openchoreo-control-plane` or an unmarked `team-*` namespace, patching `default`, and a plain Deployment in the `payments` production cell are denied; deleting a marked team namespace as the controller is allowed |
| 6 | `project-limit`, `component-limit` | `quota.projects: 2` refuses a third Project and `quota.components: 1` a second Component |
| 7 | `held-with-components` | a dropped team with a Component is `held: 1 component` for three passes and removed within 30 s of deleting it |
| 8 | `team-disappears-30s` | a dropped team's access binding and group go and its namespace deletion starts within 30 s; the time to NotFound is printed from publishing and from the removal Event |
| 9 | `removal-rate-limited` | two dropped teams are removed one per pass, the second deferred in between |
| 10 | `mass-removal-blocked`, `mass-removal-approved` | three dropped teams are blocked for three passes with a warning Event; a wrong hash is refused; the published hash removes them one per pass |
| 11 | `source-outage-stop` | a deleted, empty, hash-mismatched or invalid snapshot stops every pass with its reason, and nothing is removed |
| 12 | `idp-outage-isolated` | with ThunderID scaled to 0 for two passes, a dropped team is `deferred: idp-unavailable`, no group changes, a namespace deleted by hand is recreated, and the removal completes once ThunderID is back |
| 13 | `lifecycle-logged`, `seeded-untouched`, `single-writer` | the log holds create and remove lines for the throwaway teams, the seeded namespaces keep their creation time, and a controller restart never runs two pods and finishes a pass within 30 s |
| always | `cleanup` | ThunderID back to its replica count, probe and client pods, the unmarked namespace and e2e Components removed, the canonical snapshot republished (approved only when every orphan is `e2e-*`), and no `e2e-*` namespace, access binding or group left |

Steps 13 and 14 of the design run as one step: the log checks come before the restart, because a
restart starts a new log.

The [capstone map](capstone.md#requirement-areas) uses this controller proof for
`AREA-4`. The [two client rehearsals](demo-script.md#team-walkthrough) supply separate
`evidence.teams-portal` and `evidence.teams-cli` recordings for the interface and
integration evidence in `AREA-5`, `AREA-6` and the [expected outputs](capstone.md#expected-outputs).
`evidence.teams-browser` remains a manual observation.

### Isolated client rehearsal

On 20 December 2026, a headless browser and the installed checkout CLI each created
and removed Demo Orbit in a separate session. They used the real Teams API, planner,
controller and [observer](../scripts/capstone-demo/team_demo.py) against the
[disposable fixture](../tests/team-tenancy/lifecycle_fixture.py). Kubernetes and
ThunderID were test servers. The fixture supplied OpenChoreo's binding and cell
observations. The following identifiers are shortened.

| Client | Namespace UID | Source versions | Controller create and remove logs (UTC) |
| --- | --- | --- | --- |
| Linked view | `fda0de51` | 8 → 54 → 72 | 22:51:00 and 22:51:03 |
| `osp` | `e5597cdd` | 72 → 76 → 94 | 22:51:07 and 22:51:11 |

Both clients observed `4f7d0875c24f` → `a6a554e7c57e` → `4f7d0875c24f`. Each run
confirmed the three cells for development, staging and production had gone and the
other team identities were intact. These timings belong to the isolated fixture.

### Live preview

On 22 December 2026, the lab ran the portal configuration and teams controller from
`f1fa3f0`. The rehearsal used the developer account in headless Chrome. From both
the [catalogue import page](evidence/teams-portal-link.png) and the catalogue graph,
**Support → Teams** opened a separate tab and prompted for pairing.
**Back to OpenChoreo** returned to the signed-in portal.

The [Teams table](evidence/teams-live-list.png), `GET /api/teams` and
`just run-osp team list --live --format json` agreed on three Ready teams.
The namespace picker showed `team-catalogue`, `team-payments` and `team-platform`
alongside `default`. The screenshots mask the lab identifier.

The portal and CLI showed identical diffs within each mode. Review mode quoted
the values. The [lab preview](evidence/teams-create-preview.png) matched the
[reviewed declaration](../platform/team-tenancy/demo-orbit.yaml) byte for byte.
Each time below measures one preview from click or command to diff.

| Mode | Portal | CLI with `--dry-run` |
| --- | --- | --- |
| Review | 3.28 s | 3.37 s |
| Lab | 3.81 s | 3.52 s |

Both portal previews were cancelled before submission. No team file appeared.
A delete dry run reported `demo-orbit` absent. The source stayed at version `13569` and hash
`4f7d0875c24f…`. All team and cell identities matched the baseline.
`just plan-teams` reported no changes. `just verify-teams` passed 23 checks,
including all nine cells, with the known `portal-groups` skip.

Live publication, provisioning, deletion, cleanup and the ten-minute budget remain
unverified. `just verify evidence` skipped both client recordings and kept the
browser check manual.

### Live owner check

Later on 22 December 2026, the [portal owner update](#portal-team-owners) kept the same
snapshot hash and all 21 templates. The processed catalogue contained the default Group
and three team Groups. All five owner links resolved, including the `osp-smoke-api`
Component and its HTTP API. `just verify-teams` passed all 24 checks without a skip.

### Recorded timings

Measured by `just test-team-tenancy` on the platform cluster, 2026-12-02: run `b7469f`, after the
review fixes, every check PASS. The cluster had been rebuilt from scratch with every layer the same
day (`just create-platform`, which seeded the teams last), and the first run on it (`100f51`) gave
the same picture. A pass runs every 10 s, so a change waits up to 10 s for the next pass.

| Check | Measured |
| --- | --- |
| `team-appears-30s` | 8.1 s (2.8 s to 11.2 s across five runs, by where the next pass falls) |
| `cells-ready-120s` | 8.6 s from publishing |
| `project-bindings-30s` | 9.7 s |
| `drift-repaired` | namespace back 11 s after NotFound; label 11 s; deleted group 10 s; removed member 10 s |
| `binding-tamper-reverted` | 10 s; the protected label override was denied by `protect-cell-environment-labels` |
| `quota-follows` | 13 s for 6 cells |
| `scrape-allowed` | `up == 1` after 16 s (53 s in run `100f51`: Prometheus's discovery and a 10 s scrape interval) |
| `held-with-components` | removal started 9 s after the Component was deleted |
| `team-disappears-30s` | access binding and group gone and namespace deletion started 10.5 s after publishing; NotFound 31 s after publishing, 21 s after the controller's removal Event |
| `idp-outage-isolated` | the deferred removal completed 6 s after ThunderID answered again |
| `single-writer` | never two controller pods; the next pass finished 4 s after the restart |
| spike 1.5 | an empty team namespace with three cells reached NotFound 18 to 20 s after deletion |

**Deviation.** A removed team's namespace reaches NotFound about 20 s after the controller starts
the removal (OpenChoreo's finalizers delete the bindings' cells first), so up to about 31 s after
publishing. The requirement's bound, the access binding and group removed and the namespace
deletion started within 30 s, holds at about 10 s; the capstone row `AREA-4` records the measured
time.

### Recorded outcomes

Also observed on the platform cluster on 2026-12-02, after the review fixes:

- **An unpublished team is caught** (task 7.2). In a scratch copy of the synced tree on the server
  with a valid `teams/billing.yaml` added, `just verify-teams teams-in-sync` printed `FAIL
  teams-in-sync: billing is missing from the published snapshot; … from the namespaces; … from the
  OpenChoreo API; … from the access bindings; … from the ThunderID groups; the render of teams/
  (d5b46bdde61f…) differs from the published snapshot (4f7d0875c24f…)` and exited 1. In the synced
  tree itself every check passed (`23 passed, 0 failed, 1 skipped`, 24 rows in `VERIFY_ROWS`).
- **An interrupted run cleans up** (task 7.7). `just test-team-tenancy --steps 10,11,12` (run
  `65c3cc`) was interrupted with Ctrl-C (SIGINT to its process group) after steps 10 and 11 had
  passed, while step 12 held ThunderID at 0 replicas. The cleanup still ran and passed (`PASS
  cleanup (ThunderID back to 1; canonical snapshot republished)`, exit 130): ThunderID was back at
  its recorded 1 replica and ready, no `team-e2e-*` namespace, access binding or group was left,
  and `teams-source` held the canonical hash with no removal approval. A killed process (SIGKILL)
  cannot clean up; run the proof again, whose cleanup removes every `e2e-*` leftover.
- **Uninstall keeps the fences.** `just uninstall-team-tenancy` removed the controller, its RBAC and
  the scope guard, and kept the three team namespaces, `team-project` and
  `oss-platform-teams-project-type`: a server dry-run of a Project of type `default` in
  `team-payments` was still denied by that policy. `just install-team-tenancy` brought the
  controller back, and its first pass was `converged` with `applied=0`.
- **Fences after the review.** The controller's Events grant is now namespaced: `kubectl auth
  can-i create events` as the controller answers `yes` in `oss-platform-teams` and `no` in
  `kube-system`, and removal Events were still recorded. With the metrics peer narrowed to the
  Prometheus pods, `just query-prometheus 'up{namespace="oss-platform-teams"}'` returned 1 for
  the controller.

## Spike results

Recorded on the platform cluster (k3s v1.36.6, OpenChoreo v1.3.3, ThunderID chart 1.0.1) on
2026-12-02 before the controller was written. Every spike object was removed afterwards (1.10).

| Spike | Finding | Effect on the design |
| --- | --- | --- |
| 1.1 Conventions | `versions.env` keys as described; `YQ_VERSION=v4.54.3` (with a leading `v`), `KUSTOMIZE_VERSION=5.8.3`; `yq` and `kustomize` are already in `TOOLS_CHECK` and `TOOLS_SERVER`; ruff 0.17.6 was already pinned in `tools/`. Server recipes resolve to `scripts/<capability>/<recipe>.sh` (the repository's convention), the helpers exist in `scripts/lib/`, the bring-up recipe is `create-platform`, ThunderID's Service is `thunder-service.thunder:8090`, the gateway `thunder.openchoreo.localhost:8180`, the reference objects are in `default`, the agent is `openchoreo-data-plane/cluster-agent-dataplane`, the rows use `scripts/lib/report.sh`'s format. The short name `prb` also matches `probes.monitoring.coreos.com`, so scripts use `projectreleasebindings.openchoreo.dev` | Recipe scripts live in `scripts/team-tenancy/`; only mypy 2.4.1 is a new pin |
| 1.2 Credentials | `credentials.json` has `thunder-system-app-client-secret` and `automation-client-secret`; the System client id is `openchoreo-system-app`; `credentials.py ensure` creates the namespace of a derived entry. The System application refuses HTTP basic client authentication (`unauthorized_client`) and accepts `client_secret_post`. Tokens: System from the gateway URL and from a pod through the Service URL, both HTTP 200 with audience `http://thunder.openchoreo.localhost:8180/mcp` and scope `system`; `oss-platform-automation` HTTP 200 with audience `oss-platform-automation` | The derived entry, not the stdin-copy fallback; the adapter posts the secret in the form |
| 1.3 Project type | With the agent quota role, all three bindings reached `Ready` and `ResourcesReady` ("All 4 resource(s) ready"); each cell had OpenChoreo's labels, `oss-platform.dev/team`, the quota, the LimitRange and exactly the two policies. A `team` that does not match the namespace fails rendering (`RenderingFailed: … team must match the project's team namespace`) and the cell keeps its labels. A foreign `environmentConfigs` key is accepted, not rejected, despite `additionalProperties: false`. Without the agent role: `ResourceApplyFailed: … resourcequotas "team-quota" is forbidden: User "system:serviceaccount:openchoreo-data-plane:cluster-agent-dataplane" cannot patch resource "resourcequotas"` | No fallback needed (`oc_merge` with a map literal and `metadata.projectNamespace` work); the controller's exact `environmentConfigs` comparison is what removes foreign keys |
| 1.4 Isolation | k3s enforces the policies: a project-visibility endpoint answered from its own cell and was refused (connection refused, at once, not a timeout) from another project's cell and from another namespace's cell; the probe passed its readiness probe under default deny; a pod without resources got 500m/512Mi limits and 50m/128Mi requests; Prometheus scraped it with `up == 1` once the PodMonitor set `fallbackScrapeProtocol: PrometheusText0.0.4` (busybox `httpd` sends no Content-Type); the data-plane gateway pod carries `openchoreo.dev/system-component=gateway` | No `ipBlock` fallback; the isolation scenarios accept "refused or timed out" |
| 1.5 Deletion | `kubectl delete ns team-spike` (three bindings and cells, no Components) to NotFound: 19.9 s, 18.7 s and 18.2 s | The removal order stays namespace-last with no binding deletes; no capstone deviation |
| 1.6 ThunderID API | Every call as designed: `GET/POST /groups/tree/default` (201; 409 `GRP-1004` for a duplicate name), `PUT /groups/{id}` (needs `name` and `ouId`), `GET /groups/{id}/members`, `POST …/members/add` (idempotent) and `…/members/remove`, `DELETE /groups/{id}` (204; 404 `GRP-1003` when missing), `GET /users?filter=username eq "…"`, `POST /users/tree/default` (201, type `openchoreo-user`, `email` required, `password` as an attribute; 409 `USR-1014` for a duplicate). Lists page with `offset` and `limit`; a group's members are not in the group list. Recorded in [`tests/team-tenancy/fixtures/idp/`](../tests/team-tenancy/fixtures/idp/) | No fallback needed |
| 1.7 Authorisation | `POST /api/v1/authz/evaluates` takes snake_case fields (`subject_context`, `entitlement_claim`, `entitlement_values`) and accepts the automation token: allow in `team-spike` ("entitlement value 'team-spike' authorized"), deny in `default` ("no matching policies found") | `authz-allow` and `authz-deny` are automated, not manual |
| 1.8 Admission | As the controller with `--dry-run=server`: deleting `openchoreo-control-plane` and an unmarked `team-spike-unmarked` denied by `oss-platform-teams-scope-guard`, deleting the marked `team-spike` allowed, patching `default` denied, an access binding granting `admin` denied, an Environment in `default` denied; as an operator, a Project of type `default` in a team namespace denied and in `default` allowed. A Project created through the OpenChoreo API without a type is defaulted to `default` and refused with HTTP 422 and the policy's message; the portal's create form posts to the same API (not exercised in a browser) | As designed; users create projects with `osp` or `occ` |
| 1.9 Portal groups | The v1.3.3 portal skipped the ThunderID module because `thunder.baseUrl` was missing. The module accepts a static token, but the System token expires after an hour and the ThunderID group list omits members. | The original check skipped. The controller now publishes [portal team owners](#portal-team-owners) through the organisation file. |
| 1.10 Cleanup | No namespace labelled `oss-platform.dev/team`, no `team-` group and no spike user left | — |
