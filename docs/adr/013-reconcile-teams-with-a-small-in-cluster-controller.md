# ADR 013: Reconcile teams with a small in-cluster controller

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

Teams are files in `teams/` (one `teams/<name>.yaml` each), and each team maps onto a dozen
OpenChoreo, ThunderID and Kubernetes objects: a control-plane namespace with environments, a
pipeline, a team project and its release bindings, a quota, an access binding and an identity
group. The capstone asks for a team's namespace within 30 s of creating the team, its removal with
the team, and level-triggered reconciliation, and the course's own operator had two known defects:
it was edge-triggered (a namespace deleted by hand stayed deleted), and an unreachable source wiped
every team namespace. Something has to turn the files into those objects, keep them true when they
drift, and remove a team without ever removing one by mistake. Facts checked on 2026-12-02 against
OpenChoreo v1.3.3 and ThunderID 1.0.1 on the platform's k3s v1.36.6 cluster.

## Decision

A small controller in the cluster reconciles teams: one Deployment in `oss-platform-teams`, written
in standard-library Python, that runs one level-triggered pass every 10 s. Each pass reads the one
published snapshot of `teams/` (the ConfigMap `teams-source`, written by `just apply-teams` with its
SHA-256), observes every team-owned object and ThunderID group, plans the differences and applies
them with server-side apply. Recipes publish, approve, preview and inspect; they never write team
objects themselves. The controller runs on a pinned upstream Python image with its code mounted
from a ConfigMap, under a service account that an admission policy fences to `team-*` names.

## Reasons for the decision

A pass that lists everything is level-triggered by construction: it survives missed events,
restarts and outages without bookkeeping, and a hand-deleted namespace is back within one interval
(about 10 s, measured by `just test-team-tenancy`). Polling meets the 30 s bound with margin at this
scale: a converged pass makes about 40 reads and no write to team objects. The removal guards (a
hard stop on a missing, unreadable, mismatched, invalid or empty source; one removal per pass; an
approval bound to the snapshot hash for more than two; holds for teams with Components; no removal
while ThunderID is down) live in one pure planning function with unit tests, and they run under a
fenced service account instead of an operator's admin rights.

| Alternative | Reason not chosen |
| --- | --- |
| `just apply-teams` renders and applies the objects itself | Level-triggered only while someone runs it: a namespace deleted at 10:00 stays deleted until the next manual run, so the self-healing claim would rest on a person, and the delete guards would run with full admin rights |
| A kopf or client-go operator with watches | Needs a built image and a registry, which the platform rules out on the server ([ADR 005](005-pull-images-from-public-registries.md)); adds dependencies to scan; watches buy nothing at three teams |
| kro or Metacontroller mapping a Team resource to objects | One more platform component, and neither manages ThunderID groups or rate-limited, approval-gated deletion |
| A `Team` CRD applied with `kubectl apply -f teams/` | Removing a file would not remove its object without pruning, so the same orphan logic and guards would be needed twice; `osp` also wants plain files |

## Consequences

**Positive:**

- One versioned file per team is the whole interface; the cluster follows it within a pass, and an
  outage, a broken file or an empty folder can never remove teams.
- Every per-team object is a stock OpenChoreo, ThunderID or Kubernetes resource that the portal,
  `occ`, `osp` and the guardrails already understand.

**Negative:**

- Code delivered in a ConfigMap is unusual; it is reviewed like any code, stays far below the
  1 MiB limit, and a unit test keeps the generator list complete.
- One replica without leader election: `strategy: Recreate` prevents overlap, and while the pod
  restarts nothing reconciles (and nothing is deleted).
- The controller uses ThunderID's System client, which is full ThunderID administration. A
  dedicated, narrower ThunderID application for the controller is a tracked follow-up.

**Neutral:**

- The snapshot is published from the working tree that the workstation synced to the server, so
  the rule is to publish from an up-to-date `main` after review; `just verify-teams`
  (`teams-in-sync`) shows an unpublished or unmerged edit.

## Related documents

- OpenSpec change `add-team-tenancy`: design D3 (this decision), D4 (standard-library Python on a
  pinned image, code from a ConfigMap) and D6 (ownership marks, guards and the admission fence).
- [Team tenancy](../team-tenancy.md), the layer's operator guide.
- [ADR 005](005-pull-images-from-public-registries.md): no image builds on the server.
- OpenChoreo: <https://openchoreo.dev/docs/>; ThunderID API: <https://github.com/thunder-id/thunderid/tree/v1.0.1/api>.
