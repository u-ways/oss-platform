# Investigate a service

Open the service and choose its environment. **Diagnostics** explains the strongest
current evidence. **Canary** shows which revision is running. **Architecture** lets
you follow an endpoint to its backing service. These views are read-only.

Check the namespace, project, component and environment before following evidence.
For example, the [Payments production record](../releases/team-payments/osp-smoke-api/production.yaml)
declares a target. Only an authorised observation can establish what is running.

## Reading the evidence

Each source has its own observation time. A condition transition, warning or
measurement can be older. If a source times out, retry the same selection. For
denied access, check the signed-in account and ask the project owner about access
to that resource. Group ownership alone grants no permissions. An empty,
unavailable or stale source cannot tell you whether a service is healthy.

The module uses the portal host with the caller's existing access, following
[ADR 014](adr/014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md).
The host must replace the session when the account changes. Changing selection or
account cancels outstanding reads. Each read has an eight-second limit. There is
no fallback account, global proxy, dashboard scrape or stored response.

## Permitted fields

The host supplies the four selection fields to every read. A ready response needs
an observation time. The reader projects only known fields into view state.
Unrecognised messages, arbitrary status text, log bodies, environment values,
configuration, tokens and Secret nodes stay out of summaries and links.

| Source | Fields and checks |
| --- | --- |
| Component | One object with matching `metadata.namespace`, `metadata.name` and `spec.owner.projectName`. `spec.componentType.name` identifies the delivery model. Lists are ambiguous. |
| ReleaseBinding | Match `metadata.namespace`, `spec.owner.projectName`, `spec.owner.componentName` and `spec.environment`. Use `metadata.name` and `spec.releaseName` to scope the tree. Compare `metadata.generation` and `status.observedGeneration` with condition generations when available. Read `status.lastSpecUpdateTime` and known condition types, status, reason and transition time. |
| Resource tree | The host adds `bindingName` and `releaseName` to the binding's `k8sresources/tree` response. Use a single `dataplane` entry in `renderedReleases`. Check any RenderedRelease owner and environment. Runtime namespaces can differ from the control namespace. |
| Resource node | Allow Deployment, ReplicaSet, Pod, Rollout, AnalysisRun, HTTPRoute and Service. Match `kind`, `namespace`, `name` and `uid` through `parentRefs` or owner references. Read creation and deletion times, Deployment revision annotations, Rollout hash labels and known container waiting reasons. |
| Events | The host associates each binding's `k8sresources/events` response with the exact node it queried. Use warning type, known reason, count and first or last timestamp. A warning alone cannot establish an admission denial. |

For example, this synthetic event batch references a pod in the selected tree.

```json
[
  {
    "kind": "Pod", "namespace": "dp-test-payments", "name": "api-pod", "uid": "pod-api-pod",
    "events": [{"type": "Warning", "reason": "BackOff", "count": 2, "lastTimestamp": "2026-12-10T13:12:00Z"}]
  }
]
```

## Evidence links

Only the host can supply links to the service, events, logs and metrics for this
selection. Use the displayed resource name and time to narrow a native view
manually. A missing destination means that no scoped link is available. The
[Rollouts dashboard](progressive-delivery.md#dashboard) and
[Grafana](observability.md#access) have separate access arrangements.

## Which failure comes first

An admission rejection on the selected binding leads. A recognised constraint
opens specific remediation in the same view. Separate dry runs also produce
[denial events](policy-guardrails.md#reading-a-denial), so events alone cannot prove
that the release was rejected.

For a waiting pod, follow its exact parent ReplicaSet to the Deployment and
compare revision annotations. For a production canary, compare the set's hash
with the linked Rollout's current hash. A current pod failure takes precedence
over a generic unready binding. The most recent corroborating warning breaks a
tie, followed by the resource name. If the cause remains unknown, check the
binding conditions. See [CLI troubleshooting](osp-cli.md#troubleshooting).

An observed `ImagePullBackOff` suggests checking the tag and package visibility.
Repeated warnings are grouped by pod and reason. The evidence links show when
the native view preselects ten minutes. Adjust the window for earlier events.

## Read a production canary

For a production `deployment/rollout-service`, first check the **bound release**.
Then inspect the observed Rollout. Under [ADR 011](adr/011-ship-production-as-a-canary-through-workloadref.md),
its `spec.workloadRef` points to the same-named Deployment in the same runtime
namespace. That Deployment supplies the pod template and may correctly have zero
replicas. Without a unique matching pair, Rollout health stays unknown.

The tree supplies the Rollout's desired replicas, generation, observed generation,
phase, pause conditions, current step, `stableRS` and `currentPodHash`. The last
`setWeight` through that step is the candidate target. The display numbers steps
from one. For example, in a synthetic four-pod rollout, index 1 can mean a pause
for promotion at a 25% target with three stable pods and one candidate ready.
This describes replicas. Traffic share requires independent request evidence.

Counts come from the linked ReplicaSet's `status.readyReplicas`, or from visible
pods' Ready conditions when the count is missing. Conflicting counts or ambiguous
sets leave readiness unknown. Outside production, check the Deployment's observed
ready count against its own `spec.replicas`.

## Analysis and recovery

Match the AnalysisRun to the Rollout by owner, runtime namespace and the
candidate's `rollouts-pod-template-hash`. When the controller names a current
background run, the name must also agree. Compare the run phase with the latest
sample for each reported metric. A pending sample, failed scrape, low success rate
and query error each need different follow-up. A failed measurement can still
belong to a running analysis.

The [analysis template](progressive-delivery.md#analysis) gives both an idle
candidate and a missing request counter a success score of 1. The view requires
independent `metrics` evidence with the same runtime namespace, candidate
revision and one-minute window ending at the success-rate query. Only a measured
zero establishes no candidate traffic. A share also needs a non-zero total for
the same selection and window. For example, these are synthetic inputs.

```json
{
  "namespace": "dp-test-payments", "revision": "c684db8f9",
  "windowStart": "2026-12-10T13:09:00Z", "windowEnd": "2026-12-10T13:10:00Z",
  "requests": 0, "totalRequests": 12
}
```

After an abort the phase can remain Degraded. Check that all desired replicas
are ready on the stable revision and the candidate has zero remaining pods.
A draining or unready candidate still counts. The binding is a separate check.
Its last reconciled change must predate the abort to confirm it is unchanged.
Even restored replicas cannot establish that the release has been corrected.

## Follow a resource

Open **Architecture**. Expand an endpoint under **Declared** and follow its route.
Under **Observed**, expand a reference to see its source. Choose **Inspect** for
the matching target or the source itself. The diagnostics panel keeps the service
and environment and shows the runtime namespace and available evidence. Press
Escape or choose **Back to relationships** to return to the originating control.
Use Tab to move between controls and Enter to open them.

The component supplies the project and any declared `backstage.io/owner` group.
The current Workload must have the same namespace, project and component. It
supplies named endpoints, protocols and ports, endpoint dependencies and resource
references. It can differ from an earlier release snapshot.

The runtime list needs explicit references from the authorised data-plane tree.
Each HTTPRoute backend must be a core Service reference. The endpoint label
selects a declaration for comparison. The `rollout-service` template targets the
component-named Service and the declared port. A difference is shown even when
the target cannot be inspected. Only unique, visible targets in the same runtime
namespace open. A shared label, project or namespace cannot establish a
dependency. A configured route alone says nothing about actual requests.
