# ADR 017: Limit team publication to one reviewed lab rehearsal

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-20 | u-ways | u-ways | none |

## Problem statement

[ADR 013](013-reconcile-teams-with-a-small-in-cluster-controller.md) publishes the reviewed
team files from updated `main`. [ADR 015](015-register-each-app-as-a-component-in-its-teams-project.md)
keeps team creation in pull requests. The ten-minute demo needs to show the same team
appearing and disappearing through two clients without depending on two separate merges.

## Decision

Review [Demo Orbit](../../platform/team-tenancy/demo-orbit.yaml) **and its removal** together.
The sole exception to the publication sequence in ADRs 013 and 015 is one explicitly enabled
lab session in a clean, dedicated worktree at the reviewed revision of `main`. The operator
must specify the authorised lab cluster's identity. The session can add this exact file to
`teams/` if the name is free, then remove its own unchanged, empty team. A new rehearsal
requires a fresh session after verified cleanup. An accepted ADR authorises the code path.
Each live run still needs the lab owner's permission.

Everything else prepares a one-file change for ordinary review. Both `osp` and the linked
view use the same workstation API. The portal entry is a
[Backstage Support link](https://github.com/openchoreo/backstage-plugins/blob/v1.3.3/packages/portal-app/src/components/catalog/CustomCatalogImportPage.tsx#L80).
It conveys no authority. Pairing is local and expires. The CLI uses an owner-only socket.
The [controller](../../platform/team-tenancy/controller/) remains the only writer of team
resources. No change to the admission fence, holds, approval rules or reconciliation interval.

## Reasons for the decision

A full snapshot can contain unrelated local edits. Check its exact one-team difference,
the live identities and controller plan under the server recipe lock. A
[conditional Kubernetes update](https://kubernetes.io/docs/reference/using-api/api-concepts/#updates-to-existing-resources)
using the source resource version rejects a concurrent publication. Refuse an unknown
outcome and reconcile the private operation record against the live source before retrying.

| Alternative | Reason not chosen |
| --- | --- |
| Force-apply after preview | A concurrent publisher could lose a change. |
| Permit arbitrary automatic publication | Removes review from real tenancy changes. |
| Create namespaces directly | Bypasses the source contract, level-triggered reconciliation and deletion guards. |
| Host a second control plane | Adds credentials and an always-on service for an occasional operation. |

## Consequences

- The workstation must be present, paired and able to reach the server.
- Operators must schedule rehearsals away from other publishers and lifecycle proofs.
- A conflict or interruption can leave cleanup pending. Inspect the source and recorded
  identities. Never restore an older full snapshot to recover a single team.

## Related documents

- [OpenSpec change `add-team-lifecycle-interfaces`](../../openspec/changes/archive/2026-12-20-add-team-lifecycle-interfaces/).
- [Team tenancy](../team-tenancy.md) and [demo script](../demo-script.md).
