# Follow a service from source to deployment

Choose a service and an environment in the portal. Check the owner and the bound
release first. Use **View API** for a request example, **Compare releases** to see
what differs, or **View history** to trace a change. If a release needs attention,
follow **Investigate** or **Rollout details** where available.

All four views use the signed-in account. They read the selected namespace, project,
component and environment. **Refresh service** repeats those reads. Expand
**Sources** for the observation time and access state. A missing binding means
*unbound*. A denied or unavailable read leaves the answer unknown.

## Find code in a shared repository

Choose **Teams → Payments**. **Source** beside either receipt client opens
[receipt.py](../examples/payments-receipts/receipt.py). The same file is
linked under **Source and build → Source on main** on the service overview.

| Service | Entry point | What it does |
| --- | --- | --- |
| `receipt-publisher` | `publish()` | Validates the message and publishes it to JetStream. |
| `receipt-worker` | `work()` | Pulls a message, records a result and acknowledges it. |

The two clients run on demand. An unbound service can have a known source
file while the build remains unknown. The file link opens the current
`main` branch. For deployed code use the commit on a bound release.

To identify a file, pair the Component's `github.com/project-slug` with
`backstage.io/source-location` in the form
`url:https://github.com/OWNER/REPO/blob/main/path/to/file.py`.
The portal accepts only a file path in the same GitHub repository. It
omits the shortcut if the location is missing or inconsistent.

## Check the build

The owner links to the portal Group. The repository comes from the catalogue,
the Component's `github.com/project-slug` annotation or the bound release's source.
Conflicting or invalid identities suppress GitHub links. With only a verified
repository, open **GitHub Actions** to investigate. A build result needs a matching
repository and full commit from the bound snapshot. A more recent branch build
might contain code that has never shipped.

For Payments, the [public workflow list](../platform/portal/evidence.ts) approves
[CI on the smoke API](https://github.com/u-ways/osp-smoke-api/actions/workflows/CI.yml).
The Component annotation, release source and full GHCR image tag must agree. The
browser reads up to 50 recent pushes to `main` for that workflow from GitHub.
It sends no login, referrer, selection or commit. It matches the exact revision
locally and links to the run. A private repository, an unlisted workflow, a
rate limit or missing evidence leaves the build unknown. A successful run alone
cannot establish deployment.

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

With production access and the same repository checks as the build, the portal
can compare the Payments binding to its [public production record](../releases/team-payments/osp-smoke-api/production.yaml).
It finds the most recent commit on `main` that changed that file and reads the
file at that exact revision. Both GitHub requests are anonymous. Only the
production target, release name and commit time reach the timeline. A mismatch
in binding identity, an ambiguous record or an unavailable GitHub API leaves
the comparison with Git unavailable. The OpenChoreo evidence remains visible.

## Read a registered API

Open **APIs** and choose an OpenAPI service or **Payment receipts**.
Each tab answers a different question.

| Tab | Question | What to look for |
| --- | --- | --- |
| Overview | Who can explain this API? | Its purpose, owning team, providers and consumers. For messages, follow the sender, receiver and broker links. |
| Definition | What can I send and what should I expect? | Expand a method or message to inspect inputs and responses or a sample payload. **View source** opens the original contract. |
| Try Out | What happens if I run this? | Check the development target, enter a request and inspect the result. Opening a tab sends no test. |

Definition uses the registered contract. It remains available without a
running release. OpenAPI 3.0 and 3.1 previews cover local schema references.
Use the source for details outside the preview, including external references.
For the contract bound to a specific release, use the service's **API examples**.

## Copy an API example

For [Payment receipts](queue.md), **API examples** shows the application
contract and a copyable synthetic JSON request. Expand the payload schema or
open the [interactive definition](#try-a-message-in-development). A queue
client needs no incoming HTTP endpoint.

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
destination. If kgateway replaces only that backendless match, the portal checks
the separate serving rule and its Service backend on the current route generation.
Open the [application tunnel](access.md) before using an example.

In the enhanced portal, **Try Out** always uses development. The service
view can describe a staging or production release. Opening its registered
API does not carry that environment into the console. For HTTP and GraphQL,
check the base URL, service, endpoint and bound release. **Copy URL** copies
the verified development base address without sending a request. If there is
no unique verified external development route, use **Definition** to read
the contract.
The development restriction applies to the console. A copied curl command
still describes the release you selected.

If the development service requires credentials, expand **Authentication**
and supply a development API key or bearer token. The console does not
request OAuth credentials from a separate token URL.

## Try a message in development

1. Open **APIs → Payment receipts**. Follow the sender, receiver or broker
   from **Overview**. On **Definition**, inspect the **SEND** channel, required
   fields and example. **View source** opens the exact AsyncAPI document.
2. Choose **Try Out**. The target shows the NATS subject, isolated JetStream
   broker, stream `TRY` and consumer `RUN`. **Copy subject** copies only
   `payments.receipt.requested.v1`. Keep the synthetic IDs or edit them.
   The JSON preview follows the form. **Copy example** shares a valid
   request. Viewing, editing and copying send no message.
3. Choose **Send message** once. The development runner publishes the example
   to an isolated JetStream broker. The worker checks the same request and
   payment IDs, records a synthetic result and acknowledges the message.
   No real payment or email is sent. **Copy result** shares the outcome with
   its IDs and sequence. Choose **New example** for a fresh test.

Switch to a team chat and return to the same tab to continue. Once access
is checked, the valid example and completed result stay available for the
same user. A shared page link opens a fresh example. Use **Copy example**
or **Copy result** when colleagues need the exact details.

**Processed** means the test worker recorded that receipt. **Duplicate** means
it recognised the same request and payment. Reusing a request ID with a
different payment conflicts. An unconfirmed send might have reached the
worker. Keep the IDs and investigate before retrying. Test state is temporary
and cannot establish the status of the shared queue or any real payment.

A signed-in user needs access to the registered API and publisher. Backstage
checks those permissions on each send. The portal sends neither the caller's
credentials nor any destination to the private runner. The operator can check
the installation with `just verify-receipt-runner`. If the runner is absent,
developers can still discuss, edit and copy examples.

## Trace a change

The history lists dated evidence newest first in UTC. Follow matching commits or
builds when available. Each actor belongs to that action only. A binding change
does not identify a promoter. An automatic rollback needs an event that records
it as automatic. **Recent events** opens the native view where available. Adjust
its time window to investigate an older action.

The host asks OpenChoreo for releases under the signed-in account. The timeline
shows up to ten recent snapshots for the component and the bound snapshot if it
appears earlier in the returned list. Snapshot creation applies to the whole
component. The selected environment has its own binding update and readiness
transition. A transition predating the update cannot establish readiness for the
new revision. The timeline also includes the bound source's authored time and
matching public CI runs where available. Observation times never stand in for
event times. This view has no cluster audit reader. It leaves promotions,
rollback actions and missing actors unconfirmed.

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
| `component` | Native metadata name, namespace, `backstage.io/owner`, `github.com/project-slug` and `backstage.io/source-location` annotations, plus `spec.owner.projectName`. |
| `catalogue` | Backstage `component` with name, namespace, `openchoreo.io/` identity annotations, repository and source location annotations and `spec.owner` Group reference. |
| `binding` | ReleaseBinding name, owner, environment, state, release name, generations, conditions and `status.lastSpecUpdateTime`. Optional `configurationChanges.production` pairs `releaseName` with `settings` such as `["COLOUR"]`. |
| `release` | Exact ComponentRelease with owner and `spec.workload` including `container.image`, `source` with `repository`, `commit`, `authoredAt` and named endpoints. |
| `workload` | Registered Workload owner and `spec.endpoints` for comparison. Endpoint fields include `type`, `visibility`, `basePath`, `schema.type` and `schema.content`. |
| `rollout` | `releaseName`, optional `bindingName`, Rollout name, context labels, `spec.workloadRef`, generations, deletion timestamp and `status.phase`. |
| `route` | [Observed external rows](../tests/portal/services/api-data.ts) with `endpoint`, `releaseName`, `scheme`, `host`, `port` and serving `prefix`. |
| `builds` | Runs with `repository`, full `commit`, `id`, `outcome` and optional `at` and `actor`. Reruns with different event times stay separate. |
| `history` | [Scoped records](../tests/portal/services/evidence.test.tsx) with `kind`, `at` and `release`. Binding and readiness events include `environment`. [Audited events](../tests/portal/services/history.test.tsx) can carry `actor`, `outcome` and `automatic` where recorded. |

Run `just check-portal` for the contract and fixture tests, `just test-portal-browser`
for the browser journeys and `just check` for the full repository suite. The service
journey uses the shared registry with synthetic records and local navigation. It
does not establish signed-in access, deployment health or the availability of a CI
or history integration.

## Signed-in lab check

On 23 December 2026 the Payments service overview linked the deployed commit
`c515bbd90da6` to [passing CI run 46943038345](https://github.com/u-ways/osp-smoke-api/actions/runs/46943038345).
The history showed the matching build, source commit, release snapshots and
binding update. No actor was inferred from the owner.

The comparison showed the same image in all three environments. Development
release `osp-smoke-api-6484c6f687` had the OpenAPI definition. Staging and
production used `osp-smoke-api-796979fd89`, which matched the [recorded
production target](https://github.com/u-ways/oss-platform/blob/406b39aa39b5c3a667f398156278c84ed9637fe2/releases/team-payments/osp-smoke-api/production.yaml).
Production health came from the [observed Rollout](portal-operations.md#signed-in-lab-check).

Development listed six API operations. The public health example used the
observed gateway prefix. A separate read-only request through that prefix
returned HTTP 200. The portal marked greetings as protected and metrics as
internal. No authenticated example was executed.

In the enhanced Try Out preview, executing `GET /health` from Swagger
returned HTTP 200 on the verified Payments development route. Sending one
synthetic receipt from the signed-in AsyncAPI tab returned **Processed**
with sequence 1. A second run after the tab changes returned sequence 2.
The shared queue reported zero stored, pending or unacknowledged messages
before and after the tests. The GraphQL checks use
fixtures. There is no GraphQL deployment in this example.

All APIs showed the description from the Payment receipts contract. The
Payments team page and both service overviews linked to the shared
`receipt.py` file on `main`. The publisher overview identified `publish()`
and the worker overview identified `work()`. Both clients remained unbound
and their builds showed **Unknown**.
