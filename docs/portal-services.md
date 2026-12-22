# Follow a service from source to deployment

Choose a service and an environment in the portal. Check the owner and the bound
release first. Use **View API** for a request example, **Compare releases** to see
what differs, or **View history** to trace a change. If a release needs attention,
follow **Investigate** or **Rollout details** where available.

All four views use the signed-in account. They read the selected namespace, project,
component and environment. **Refresh service** repeats those reads. Expand
**Sources** for the observation time and access state. A missing binding means
*unbound*. A denied or unavailable read leaves the answer unknown.

## Check the build

The owner links to the portal Group. The repository comes from the catalogue,
the Component's `github.com/project-slug` annotation or the bound release's source.
Conflicting or invalid identities suppress GitHub links. With only a verified
repository, open **GitHub Actions** to investigate. A build result needs a matching
repository and full commit from the bound snapshot. A more recent branch build
might contain code that has never shipped.

## Compare environments

**Compare against** changes the reference for the comparison without changing your
selection. The first choice is production when its current snapshot is available.
Expand **Release details** for the binding, image, repository, commit and endpoint
definitions. Two releases can use the same image and commit while only one contains
an OpenAPI definition. The comparison lists changed override names only. The host
needs permitted lists of literal overrides for both bindings. A missing list,
ambiguous key or Secret reference leaves the comparison unavailable.

The production Deployment stays at zero replicas by design. Production health comes
from the linked Rollout and is unknown without a current observation. A healthy
Rollout can still serve an earlier version when the new binding is not ready.
Check both statuses. A Git target describes the intended release. Matching the
binding alone cannot prove a rollout completed. See
[ADR 011](adr/011-ship-production-as-a-canary-through-workloadref.md).

## Copy an API example

Choose an endpoint if there are several. Expand an operation to review its parameters
and authentication. **Copy example** copies a curl command. If the clipboard is
blocked, use your copy shortcut on the selected text. Review the command locally
and replace any `<TOKEN>`, `<JSON_BODY>` or path placeholders. Examples for POST,
PUT, PATCH and DELETE have a comment mark on each line. Check the environment and
target before removing those marks. The explorer never asks for a token or sends
a request to the application.

Only the bound definition describes the selected release. **Open registered API and
Try Out** leads to the native portal, whose registered definition can differ. For
services with several endpoints, **Open default API and Try Out** can open another
endpoint. Check its name before use. If the release lacks a schema, the explorer
leaves its operations unknown.

The preview accepts bounded OpenAPI 3.0 and 3.1 documents in JSON or YAML. Examples
require one observed external HTTP route for this endpoint and release on the
[registered applications gateway](../platform/foundation/ports.tsv). OpenAPI server
URLs, remote references and the gateway's blocked `/metrics` rule cannot supply a
destination. Open the [application tunnel](access.md) before using an example.

## Trace a change

The history lists dated evidence newest first in UTC. Follow matching commits or
builds when available. Each actor belongs to that action only. A binding change
does not identify a promoter. An automatic rollback needs an event that records
it as automatic. **Recent events** opens the native view where available. Adjust
its time window to investigate an older action.

The shared host currently has no CI run or deployment history reader. Build
results, Git targets and audited promotions need those integrations. The timeline
can still show the bound source's authored time and the binding's recorded update
time when available. Gaps stay visible. Observation times never stand in for
event times.

## Host and fixture contract

[ServiceView](../platform/portal/services/index.tsx) consumes the shared
[portal contract](../platform/portal/contract.ts). A changed caller needs a new
host or a remount. The component check precedes all other reads. The host resolves
named destinations and omits links it cannot provide. Missing integrations return
`unavailable`. The service module has no credential, network client or event store.

The [synthetic fixtures](../tests/portal/services/data.ts) use `team-amber / amber / ledger`
and `team-blue / blue / ledger`. Each read carries the full selection and shares
one abort signal for the page load. Native objects must match the namespace and
owner. A release must also match the binding's release name. The module registers
no sample service.

| Source | Fields used from the authorised result |
| --- | --- |
| `component` | Native metadata name, namespace, `backstage.io/owner` and `github.com/project-slug` annotations, plus `spec.owner.projectName`. |
| `catalogue` | Backstage `component` with name, namespace, `openchoreo.io/` identity annotations, repository annotation and `spec.owner` Group reference. |
| `binding` | ReleaseBinding name, owner, environment, state, release name, generations, conditions and `status.lastSpecUpdateTime`. Optional `configurationChanges.production` pairs `releaseName` with `settings` such as `["COLOUR"]`. |
| `release` | Exact ComponentRelease with owner and `spec.workload` including `container.image`, `source` with `repository`, `commit`, `authoredAt` and named endpoints. |
| `workload` | Registered Workload owner and `spec.endpoints` for comparison. Endpoint fields include `type`, `visibility`, `basePath`, `schema.type` and `schema.content`. |
| `rollout` | `releaseName`, optional `bindingName`, Rollout name, context labels, `spec.workloadRef`, generations, deletion timestamp and `status.phase`. |
| `route` | [Observed external rows](../tests/portal/services/api-data.ts) with `endpoint`, `releaseName`, `scheme`, `host`, `port` and serving `prefix`. |
| `builds` | Runs with `repository`, full `commit`, `id`, `outcome` and optional `at` and `actor`. Reruns with different event times stay separate. |
| `history` | [Dated events](../tests/portal/services/history.test.tsx) with `kind`, `at`, `environment` and recorded `repository`, `commit`, `runId`, `release`, `actor`, `outcome` and `automatic` where applicable. |

Run `just check-portal` for the contract and fixture tests, `just test-portal-browser`
for the browser journeys and `just check` for the full repository suite. The service
journey uses the shared registry with synthetic records and local navigation. It
does not establish signed-in access, deployment health or the availability of a CI
or history integration.
