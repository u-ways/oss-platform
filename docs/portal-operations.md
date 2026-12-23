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
account cancels outstanding reads. A binding and its runtime evidence share one
snapshot per investigation. Service usage and Workload declarations load independently. Each
read has an eight-second limit. There is no fallback account, global proxy,
dashboard scrape or stored response across investigations.

## Permitted fields

The host supplies the four selection fields to every read. A ready response needs
an observation time. The reader projects only known fields into view state.
Unrecognised messages, arbitrary status text, log bodies, environment values,
configuration, tokens and Secret nodes stay out of summaries and links.

| Source | Fields and checks |
| --- | --- |
| Component | One object with matching `metadata.namespace`, `metadata.name` and `spec.owner.projectName`. `spec.componentType.name` identifies the delivery model. Lists are ambiguous. |
| ReleaseBinding | Match `metadata.namespace`, `spec.owner.projectName`, `spec.owner.componentName` and `spec.environment`. Use `metadata.name` and `spec.releaseName` to scope the tree. Compare `metadata.generation` with `status.observedGeneration`, falling back to the Ready condition’s observed generation. A known lag blocks tree reads. Ignore denials from earlier generations. Read `status.lastSpecUpdateTime` and known condition types, status, reason and transition time. |
| Resource tree | The host adds `bindingName` and `releaseName` to the binding's `k8sresources/tree` response. Use a single `dataplane` entry in `renderedReleases`. Check the RenderedRelease name, plane, owner and environment when supplied, otherwise match its name to the binding. Runtime namespaces can differ from the control namespace. |
| Resource node | Allow Deployment, ReplicaSet, Pod, Rollout, AnalysisRun, HTTPRoute and Service. Match `kind`, `namespace`, `name` and case-sensitive `uid` through `parentRefs` or owner references. Read creation and deletion times, Deployment revision annotations, Rollout hash labels and known container waiting reasons. |
| Events | The host associates each binding's `k8sresources/events` response with the exact node it queried. Use warning type, known reason, count and first or last timestamp. An empty batch for that node differs from an absent batch. A warning alone cannot establish an admission denial. |
| Service metrics | Observer supplies CPU usage in cores and memory usage in bytes for the selected namespace, project, component and environment. Keep only the latest valid sample and time for each series. |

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

## Check resource usage

**Diagnostics** shows CPU in millicores and memory in MiB. Each reading has
its own UTC sample time. The portal uses the
[native Observer client](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/openchoreo-observability/src/api/ObservabilityApi.ts#L351-L421)
with the selected environment's Metrics permission. It checks the last ten
minutes at 15-second intervals. Use **Open metrics** for the trend.

A missing sample leaves that reading unknown. If neither series is available,
check the service metrics entry under evidence sources. A timeout leaves the
binding and event checks running. These readings cover the service across
revisions and cannot establish how many requests reached a canary.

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
An aborted or Degraded Rollout can still need investigation when the binding
reports Ready. Follow the canary link for recovery evidence.

## Read a production canary

For a production `deployment/rollout-service`, first check the **bound release**.
Then inspect the observed Rollout. Under [ADR 011](adr/011-ship-production-as-a-canary-through-workloadref.md),
its `spec.workloadRef` points to the same-named Deployment in the same runtime
namespace. That Deployment supplies the pod template and may correctly have zero
replicas. Without a unique matching pair, Rollout health stays unknown.
If the tree omits the workload reference, the host can supply a separate Rollout
only for a visible pair. Check its name, namespace, UID and any generation and
release identifiers against the tree and binding.

The tree supplies the Rollout's desired replicas, generation, observed generation,
phase, pause conditions, current step, `stableRS` and `currentPodHash`. The last
`setWeight` through that step is the candidate target. The display numbers steps
from one. For example, in a synthetic four-pod rollout, index 1 can mean a pause
for promotion at a 25% target with three stable pods and one candidate ready.
This describes replicas. Traffic share requires independent request evidence.

Counts come from the linked ReplicaSet's `status.readyReplicas`, or from visible
pods' Ready conditions when the count is missing. Conflicting counts or ambiguous
sets leave readiness unknown. If the tree omits the stable ReplicaSet, **From
Rollout status** identifies a count from a healthy, fully converged Rollout.
Its observed generation must be current, both hashes must match and all replicas
must be updated, ready and available at the desired count. Outside production,
check the Deployment's observed ready count against its own `spec.replicas`.

## Analysis and recovery

Match the AnalysisRun to the Rollout by owner, runtime namespace and the
candidate's `rollouts-pod-template-hash`. When the controller names a current
background run, the name must also agree. Compare the run phase with the latest
sample for each reported metric. A pending sample, failed scrape, low success rate
and query error each need different follow-up. A failed measurement can still
belong to a running analysis.
Without a named current run, require a single matching run with a creation
time at or after the binding's last observed change. A separate read can fill in
a partial run with the same identity. Multiple matches leave traffic unknown.

The [analysis template](progressive-delivery.md#analysis) gives both an idle
candidate and a missing request counter a success score of 1. The view requires
independent `requests` evidence with the same runtime namespace, candidate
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
The tree observation must be at or after the reported abort time.
A draining or unready candidate still counts. The binding is a separate check.
Its last reconciled change must predate the abort to confirm it is unchanged.
If the binding summary omits the desired generation, the view can still show
its last recorded change. Restored replicas alone cannot establish that the
release has been corrected.

## Follow a resource

For the [Payments example](queue.md), **Declared messaging** links the
publisher and worker to the same API and the Platform broker where visible.
These are catalogue relationships. To check delivery, use the operator proof.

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

## Verification

Use `just install-tools` to prepare the pinned tools. Run `just check-portal`
for strict type checks and fixtures, `just test-portal-browser` for the offline
browser journeys and `just check` for the repository checks.

### Synthetic evidence

The [operations tests](../tests/portal/operations/) use synthetic responses.
On 22 December 2026 the offline Chromium harness exercised the registered views
with the following results.

| Journey | Observed in the fixture |
| --- | --- |
| Diagnostics | A keyboard round trip from a release stub to diagnostics and back retained `team-payments / payments / osp-smoke-api / production`. The browser made only local navigation requests using GET. Each host read used the full selection. Repeated image failures appeared once and the policy link focused the relevant guidance. |
| Canary | A paused four-pod release showed three stable pods and one candidate ready. A passing score without a request counter left traffic unknown. An aborted run showed Degraded alongside restored stable replicas. Switching to development replaced the canary with a one-replica Deployment. |
| Architecture | At 320 pixels in the dark theme, Tab and Enter followed an endpoint to its HTTPRoute and Service. Escape returned focus to the originating control. An unavailable tree left the Workload declaration visible. |
| Missing access | A change of account cleared a visible release immediately. A late reply could not restore it after denial. Sensitive fixture fields were absent from the rendered page and evidence links. |

### Compiled portal with synthetic data

Separate offline integration checks used the compiled portal and simulated
sign-in. The keyboard journey went from Overview to staging, through Diagnostics
to a pod with `ImagePullBackOff`, then back with staging still selected.

With service revision `1b0875b` and operations revision `4fd9b1f`, the integration
run reported all 19 compiled checks passing across the stock and enhanced
portals. At 320 pixels, each installed view kept staging selected and keyboard
focus stayed visible above the mobile navigation. These checks used synthetic
responses throughout.

### Reader limitations

The native Observer resource query has no candidate revision filter or request
counter. Canary traffic stays unknown without a separate revision-specific
source. An AnalysisRun must be visible
in the authorised tree or through a matching read. Service and HTTPRoute event
batches can be absent even when pod events are visible. A binding summary can
also omit the generation or the policy constraint. Each missing field limits
the conclusion the view can draw.

### Signed-in lab check

On 23 December 2026 the lab preview resolved the Payments team from both
the Teams directory and the API owner. At 15:50 UTC, opening Diagnostics
with Enter from the production overview kept the selection
`team-payments / payments / osp-smoke-api / production`. The bound release
link returned to `osp-smoke-api-796979fd89` in production.

The signed-in Observer returned service CPU and memory samples. The native
events, logs and metrics links carried the production environment and a
ten-minute window. Browser Back returned to the same release. Selecting
development changed the release to `osp-smoke-api-6484c6f687` and removed
the production details.

At 16:00 UTC the production Rollout reported Healthy. The portal showed
four stable replicas ready from Rollout status, the parked Deployment at
zero and no separate candidate. In development, Architecture showed the
declared HTTP endpoint and the observed HTTPRoute backend Service on port
8080. Analysis failure, abort and recovery were exercised only with synthetic
data. The live check induced no failure and changed no application release.
