# Teams

Each team has one file, `teams/<name>.yaml`. Its declaration takes effect after publication.
The teams controller keeps the cluster and ThunderID in line with the published files on every
10-second pass (see [`docs/team-tenancy.md`](../docs/team-tenancy.md)).

## The contract

[`team.schema.json`](team.schema.json) (JSON Schema 2020-12) is the public contract: tools that read
team files validate them against it rather than writing a validator of their own. The controller's
model applies the same rules, and `just check` fails if the two ever disagree. The recipe
`validate-teams` belongs to the team layer; other layers do not define a recipe of that name.
[`tests/team-tenancy/fixtures/valid/payments.yaml`](../tests/team-tenancy/fixtures/valid/payments.yaml)
is the reference file that consumers' tests parse.

## Fields

| Field | Required | Rule | Meaning |
| --- | --- | --- | --- |
| `name` | yes | 2-24 lower-case letters, digits and single hyphens; starts with a letter, ends with a letter or digit; equals the file name | The team's name; every derived name below starts from it |
| `displayName` | yes | 1-64 characters | The name people see in the portal |
| `description` | no | up to 256 characters | What the team owns |
| `codeowners` | yes | 1-10 unique GitHub user handles **without `@`** | Who reviews the team's repositories; tools add the `@` when they write `CODEOWNERS`, in file order |
| `members` | no | unique ThunderID usernames | The ThunderID group `team-<name>` holds exactly the listed members that exist; unknown usernames are reported, not fatal |
| `quota.cpu` | no | cores (`"2"`, `"0.5"`) or millicores (`"500m"`); default `"8"` | `limits.cpu` of **each cell** |
| `quota.memory` | no | whole `Mi` or `Gi`; default `16Gi` | `limits.memory` of each cell |
| `quota.pods` | no | 1-200; default 60 | Pods in each cell |
| `quota.projects` | no | 1-50; default 10 | Projects in `team-<name>`, the team project included |
| `quota.components` | no | 1-100; default 20 | Components in `team-<name>` |

A **cell** is one project in one environment: OpenChoreo renders it as its own Kubernetes namespace.
`cpu`, `memory` and `pods` apply per cell, so a team's ceiling in one environment is
`quota.projects` × the per-cell quota. The defaults leave room for a four-replica Rollout and its
canary in one cell.

Quote `cpu` (`cpu: "4"`): an unquoted number is not a string, and the check rejects it. A file needs
only `name`, `displayName` and `codeowners`; everything else has a default:

```yaml
# yaml-language-server: $schema=./team.schema.json
name: payments
displayName: Payments
codeowners: [u-ways]
```

## Derived names

| Item | Value for `payments` |
| --- | --- |
| Control-plane namespace | `team-payments` |
| Deployment pipeline | `default` (a copy of the platform's reference pipeline) |
| Environments | copies of the platform's reference environments: `development`, `staging`, `production` |
| Project type of every project | ClusterProjectType `team-project` (enforced at admission) |
| Team project | `payments` |
| Apps | Components in the team project `payments` (the `osp` golden path) |
| Extra projects | any name, type `team-project`, **no** ProjectReleaseBindings (the controller adds them) |
| Bindings | `<project>-<environment>`, unless one already exists for that project and environment |
| Cells | `dp-team-payments-<project>-<environment>-<hash>` (OpenChoreo's naming) |
| ThunderID group and JWT `groups` value | `team-payments` |
| Access binding | ClusterAuthzRoleBinding `team-payments`: `developer` in `team-payments`, `cluster-reader` everywhere |
| Portal owner | `group:default/team-payments` |
| Label on the namespace and the cells | `oss-platform.dev/team: payments` |

## Tool obligations

Tools that read teams or create projects in team namespaces must:

- validate team files against `team.schema.json` and read the flat fields above;
- use the namespace `team-<name>` and the deployment pipeline `default`;
- register apps as Components in the team project `<name>`; a tool that creates a Project uses the
  type `team-project` and never creates ProjectReleaseBindings;
- set the portal owner `group:default/team-<name>` on what they register.

## Adding, changing or removing a team

`just serve-teams` lets the [portal view and CLI](../docs/team-tenancy.md#team-journey)
prepare a single file for a new team or an eligible empty team's removal. The clients
protect the seeded teams `platform`, `payments` and `catalogue`. Only the
[authorised rehearsal](../docs/demo-script.md#team-walkthrough) can publish the
reviewed Demo Orbit declaration and its removal directly.

1. Open a pull request that adds, edits or deletes `teams/<name>.yaml`. `just check` validates it.
2. After review and merge, refresh the request in Teams. Stop if the refresh fails,
   the team's identity or eligibility has changed, or the name is now occupied.
   The operator runs `just plan-teams` from a clean, updated `main`. Stop on unexpected changes.
3. From that same checkout, the operator runs `just apply-teams`. It publishes the whole
   folder and waits until the controller has observed the new snapshot. It does
   not repeat the client checks. Follow the
   [team journey](../docs/team-tenancy.md#create-observe-and-remove) for readiness and cleanup.
4. Removing more than two teams at once is blocked until you approve that exact snapshot, after
   publishing it: `just approve-team-removal <hash>` with the published hash that `just apply-teams`
   and `just show-team-status` print. A team that still has Components is held until they are
   moved or deleted.

`just validate-teams` checks the folder on its own; `just show-team-status` shows the last pass.
