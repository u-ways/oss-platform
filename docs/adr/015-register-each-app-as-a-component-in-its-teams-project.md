# ADR 015: Register each app as a Component in its team's project

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

Every team has its own OpenChoreo namespace `team-<team>` with one team project `<team>` of the
`team-project` type, whose bindings carry the team's quota and default-deny ingress (ADR 013). The
`developer` role a team's group holds there may create and update Components and Workloads but not
Projects ([default roles at v1.3.3](https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/helm/openchoreo-control-plane/values.yaml)),
and the portal resolves a Component's `backstage.io/owner` annotation before its Project's
([Backstage entity ownership, v1.3.x](https://openchoreo.dev/docs/platform-engineer-guide/backstage-ownership/)). `osp` has to decide where an app lives,
how its owner is recorded and what changing the owner means. Checked live on 2026-12-02: a Component
created by a team member appeared in the portal with owner `group:default/team-payments`, and deleting
it removed its release bindings and releases.

## Decision

An app is a repository plus one Component of the same name and one Workload `<app>-workload` in its
team's project, of the golden-path type `deployment/rollout-service` with automatic deployment.
`osp` sets the owner annotation and the label `app.kubernetes.io/managed-by: osp`, never creates,
changes or deletes Projects, and changes or deletes only resources carrying that label. Ownership
lives in the repository too: the topic `team-<team>` claims it, and `catalog-info.yaml` and the first
`*` rule of `CODEOWNERS` name the team. Changing the owner is a move: the registration is recreated in
the new team's namespace, the new `development` binding must be Ready, and only then is the old one
deleted. Apps already promoted beyond `development` are refused.

## Reasons for the decision

The team project is where the platform gives a team its quota, isolation and environments, and team
members can register there with their own rights. Access follows the namespace, so a transfer that
only rewrote the owner annotation would show an owner whose members cannot reach the app.

| Alternative | Reason not chosen |
| --- | --- |
| One Project per app | The developer role cannot create Projects, so every app would need a platform-engineer login, and each Project would rely on the team controller for its bindings |
| A records-only transfer | The portal would name an owner whose members cannot reach the app |
| Moving promoted apps too | Staging and production deployments would be dropped; that is a platform migration |

## Consequences

**Positive:**

- The team's quota, network isolation and environments apply to every app without extra objects.
- A transfer is safe to interrupt: the old registration stays until the new one runs.

**Negative:**

- The portal shows one System per team, not per app.
- Promoted apps move only through a documented platform migration.

**Neutral:**

- Removing an app stays a manual owner action, and creating a team stays a teams-as-code pull request.

## Related documents

- OpenSpec change `add-osp-cli` (design D6, D8 and D11) and the `team-tenancy` capability's tool
  obligations in [`teams/README.md`](../../teams/README.md).
- [`docs/osp-cli.md`](../osp-cli.md), [ADR 013](013-reconcile-teams-with-a-small-in-cluster-controller.md),
  [ADR 014](014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md).
