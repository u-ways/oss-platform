# Developer portal

The enhanced frontend runs inside OpenChoreo. It uses the existing sign-in,
catalogue, API pages and [tunnels](access.md#openchoreo). The control plane still
installs the stock image by default. Building the frontend leaves that choice alone.

## Find a service

With an enhanced image installed, keep `just open-portal` running on the workstation
and sign in at [OpenChoreo](http://openchoreo.localhost:8180). Reuse an existing
tunnel if it already forwards the gateways.

1. Choose **Find a team** on Home or **Teams** in the sidebar. On a phone, open
   **Menu** first. Search by team name or project description.
2. Open a team. **What this team owns** links to the projects, services and APIs
   visible to you. From an API, the Group owner opens the same overview.
   With the [receipt example](queue.md) installed, Payments also owns the
   **Payment receipts** AsyncAPI beside its HTTP APIs. [Read a registered
   API](portal-services.md#read-a-registered-api) to find the people behind it
   and explore its contract. Use [Try Out](portal-services.md#try-a-message-in-development)
   to send an isolated synthetic example. Every Try Out console targets
   development only, even when you start from another environment.
3. Open a service and choose an environment. Follow a deployment to keep its
   environment selected. Use **Catalogue entry** for the native tabs. Browser
   Back returns to the previous selection.

For example, a reader with the right access could follow `group:default/team-payments`
from the `osp-smoke-api` HTTP API to Payments, open the service, choose staging
and select **Diagnostics**. The two specialist modules are optional. Without the
service module the links lead to the catalogue or a bound release. Without the
operations module there is no Diagnostics tab. Existing **Definition**, **Try Out**
and **Create** bookmarks continue to work.

### Pick up where you left off

- Use a service's star to add or remove a Backstage favourite. Native catalogue
  stars use the same signed-in settings. A failed save leaves the control available
  for another attempt.
- **Recently visited** holds up to five scoped service references. **Forget team**
  removes the last team. **Clear history** removes both lists for this account on
  this browser. Favourites are separate. Sign out when leaving a shared workstation.
- **Recent deployments** shows up to five dated bindings from the services checked
  so far. **Updated** uses the last recorded spec update, falling back to **Created**
  when only creation time is known. **Observed** gives the read time. Use
  diagnostics to check application health. **Load more services** expands
  the selection in batches of twelve, starting with recent and favourite services.
- **Refresh** checks current access and reads again. If access is denied, check
  the team and environment. If a source is unavailable, check the tunnel and
  **Try again**. An empty list describes only a successful read. Other sections
  remain usable when one fails.

### Request access or manage teams

A Group identifies an owner. It contains no member list and grants no access.
For Payments, request a reviewed change to `members` in `teams/payments.yaml`
using your ThunderID username. An operator [plans and publishes the reviewed
change](team-tenancy.md#publishing). Sign out and back in once ThunderID updates.

**Manage teams** opens the [paired workstation companion](team-tenancy.md#open-teams)
in a new tab. **Create → Import to Catalog → Support → Teams** still opens it.
If the page is unavailable, start `just serve-teams` in a private workstation
terminal, leave it running and reopen the link. Enter the single-use code only
in that companion. The portal never sends a code or token to the loopback address.
The same review and publication rules apply.

## Preview a new service

Choose **Create a service** on Home or a team page. Select a visible team and
enter an app name. Use 3 to 40 lower-case letters, digits and single internal
hyphens, starting with a letter. Avoid team names and [reserved repository
names](../cli/src/osp/naming.py). The portal checks visible Groups. The CLI
checks the team files in your checkout, which may include unpublished changes.

Follow the [workstation prerequisites](osp-cli.md#before-you-begin) for the tools,
GitHub owner login, OpenChoreo tunnel and `just login-occ`. Copy the preview to a
terminal in your platform checkout. If clipboard access fails, select the command
text and copy it manually. Copying never runs a command. For example, these
read-only checks and the final dry run use a fictional app.

```bash
just run-osp doctor
just run-osp team list
just run-osp app list --team payments
just run-osp app create orders-api --team payments --dry-run
```

Review the plan against the [app creation guide](osp-cli.md#create-an-app).
Creation in the terminal prepares the repository and ownership, registers the
Component, waits for external CI to publish the image, then registers the Workload
and waits for development. The first GHCR package must be public. Use **Check the
catalogue again** to find a registered service after the catalogue refreshes.
Returning from the guide rechecks access. A valid preview stays in memory on
the same page for the same account. Reloading the page clears it.

## Build and verify locally

Use the workstation checkout. `just install-tools` installs the pinned Node,
Chromium and test packages. The npm manifest and lock in `.tools/portal/` are
generated entirely from [versions.env](../versions.env). Change pins there and
run the installer again. No npm lock belongs in the source tree.

```bash
just install-tools
just check
```

The portal checks in `just check` need no cluster, login, Docker daemon or
published portal image. The existing render step fetches pinned charts on a cold
cache. To run the portal checks individually, use `just check-portal` for types
and unit tests, `just test-portal-browser` for Chromium and `just check-portal-render`
for the control plane. Chromium uses synthetic data in a fresh offline profile.

The full build is separate. The preparation step downloads the public release
and fills a local Yarn cache. The offline build verifies the source archive,
bundled Yarn, immutable upstream lock and OpenChoreo version before compilation.
The workstation needs `patch` and the usual Linux build tools.

```bash
just build-portal --prepare
just build-portal --offline
just test-portal-browser --built
```

The build compiles the stock frontend before applying the
[frontend patch](../scripts/portal/portal.patch). The patch passes features to
the portal factory and places Teams in the sidebar.
The [Backstage integration](../platform/portal/backstage.tsx) registers the Home
layout, managed Group overview, entity shortcuts, settings and new routes. The
pinned workspace type-checks this integration as well as the available modules.

`just build-portal --catalogue` exercises the pinned importer, AsyncAPI parser,
Backstage relation and permission tests. The full build runs them too. The
[catalogue patch](../scripts/portal/catalogue.patch) adds the application file on
a full import only when all three registrations agree. Reading the receipt API
requires the caller's right to view the publisher. Other API entries keep their
existing policy.

The build itself runs the compiled browser tests. The last command repeats them
against the existing bundles. The tests use the pinned backend's config filter and
HTML template renderer, the platform's Support entry, a synthetic sign-in redirect
and intercepted catalogue and OpenChoreo responses. They open the stock namespace
template without submitting it and check release bookmarks, API tabs and owner
navigation. Set `PORTAL_SCREENSHOTS=1` before `just test-portal-browser --built`
to save synthetic views in `.render/portal/screenshots/`. A real ThunderID login,
live authorisation and live service health need a separate authorised rehearsal.

## Package and roll back

`just build-portal --image` builds and tests both bundles and creates a local
`localhost/oss-platform/portal` image tagged by a hash of its build context.
Use the tag printed by the recipe. Upstream asset hashes can vary between
builds from the same pins. Packaging needs a local Docker daemon and access to
the public stock image. The
[digest-pinned base](https://github.com/orgs/openchoreo/packages/container/openchoreo-ui/1462395949)
must match the app version, configuration and backend layout. The image replaces
`/app/packages/app/dist/` with the tested frontend and replaces two module
entry points for catalogue processing and permissions. A disposable container
with no network runs the packaged catalogue against synthetic OpenChoreo data.
It checks SQLite, allowed and denied reads and withdrawal. Source maps, browser
fixtures, screenshots and the separate `.render/portal/stock/` stay out of the
image. The recipe neither publishes nor installs the image.

`just check-portal-render` compares two renders of the pinned control-plane chart.
The local example changes only `backstage.image.repository` and `backstage.image.tag`.
The check removes just that container image from the output and compares every
other rendered field. It verifies sign-in, authorisation, redirect flow, the Support
link, the read-only `portal-team-groups` mount, ephemeral SQLite catalogue and disabled workflow builds. The
build separately checks the stock organisation file and fourteen template locations.

### Preview on the lab cluster

The public stock image remains the [control-plane default](../platform/openchoreo/control-plane/values-control-plane.yaml).
For an authorised lab rehearsal, run `just preview-portal <tag>` on the workstation.
Use the 64-character tag printed by the latest successful `just build-portal --image`
in this checkout. The portal can briefly disconnect during the change.

The preview checks the tag and Docker ID in `.render/portal/receipt` before sending
the image through the delegated connection. The server checks the archive, the
loaded image and the single k3d node's image. It changes only the Backstage
container image and waits for the rollout and portal HTTP endpoint. It creates no
registry and sends no Docker settings or credentials. A failed rollout attempts
to restore the previous image if the deployment still belongs to this change.
If the deployment changed concurrently, inspect it before retrying.

With the tunnel ports free, run `just verify-teams portal-groups` and
`just verify-portal-access`. Then run `just open-portal`, sign in and check the
catalogue, API tabs, ownership, service journeys and **Support → Teams**.

### Restore the stock portal

The default ephemeral SQLite catalogue is rebuilt on replacement. Stock has no
receipt enrichment. It preserves the registered Components and leaves the
[queue lifecycle](queue.md#withdraw-the-example) separate.

Run `just switch-portal stock` to restore the stock image without rebuilding or
publishing. This is safe to repeat. Use native entity bookmarks after restoration
and repeat the sign-in and catalogue checks. The temporary preview leaves Helm
values, catalogue locations, team files, permissions and applications unchanged.

### Signed-in lab check

On 23 December 2026 the signed-in preview showed the Payments project,
`osp-smoke-api` and its HTTP API on the same Group overview reached from
Teams and the API owner link. The native Definition and Try Out tabs remained
available. The service setup preview selected Payments and produced a dry run
for `orders-api`. It created no resources.

The portal, sign-in redirect, issuer and Observer checks passed. The catalogue
initially resolved five owner links across three managed team Groups. With
the queue example installed, all nine owner links resolved. See the
[release and API checks](portal-services.md#signed-in-lab-check) and
[operational checks](portal-operations.md#signed-in-lab-check).

## Module interface

The [contract](../platform/portal/contract.ts) passes `context`, `view` and `host`.
[Staging](../scripts/portal/stage-portal.sh) registers named exports from the
available `services/index.tsx` and `operations/index.tsx`. `ServiceView` handles
`service`, `compare`, `api` and `history`. `OperationsView` handles `diagnostics`,
`canary` and `architecture`. Omit a link when `host.href` returns `undefined`.
Native destinations are `owner`, `definition`, `logs`, `events` and `metrics`.

Each read takes a source, a scoped selection and an `AbortSignal`. Share a signal
for one load. A selected-component refresh begins a fresh set of reads. The host
checks the signed-in caller, exact component identity and release-binding access
in each environment. Switching account or selection cancels prior work. A
comparison across environments stays within one component. A different source
or release must never be substituted for missing evidence.

The following examples are **synthetic**. They describe the allowed projections
in the [host](../platform/portal/host.ts), [bindings](../platform/portal/bindings.ts)
and [resource tree](../platform/portal/resources.ts). A field can be absent. The
[test fixtures](../tests/portal/example.ts) give complete examples.

```json
{"namespace":"team-payments","project":"payments","component":"osp-smoke-api","environment":"staging"}
```

| Source | Fields and example |
| --- | --- |
| `catalogue` | Component, visible owner and project, and provided APIs. Kind, name, namespace, owner, system and selected OpenChoreo identity, endpoint and repository annotations. For example, `group:default/team-payments`. |
| `component` | Verified metadata name, namespace, owner and repository annotations, project owner and component type name such as `deployment/rollout-service`. |
| `workload` | Resource name, namespace and owner. Container image, source repository, full commit and author time. Named endpoints with type, port, base path, visibility and schema type and content. Endpoint dependency name, component, project and visibility, plus resource reference names such as `store`. |
| `binding` | Name, namespace, owner, environment, release name, corroborated conditions and last spec update. A comparison may name changed literal settings such as `MODE` alongside the other release. Values and hashes stay out of the result. |
| `release` | The ComponentRelease identified by the binding, such as `snapshot-staging`. Only its name, namespace, owner and the workload fields above. |
| `route` | Endpoint, scheme, host, tunnel port, serving prefix and release name. For example, `http`, `staging-team-payments.openchoreoapis.localhost`, `19080` and `/osp-smoke-api-http`. A metrics rejection rule cannot establish a serving route. |
| `tree` | Binding and release names, the matching data-plane rendered release and selected nodes. Node identity, ownership, timestamps, generation, revision, scoped labels and conditions. Replica counts, Pod state and reason codes, Service ports and HTTPRoute gateway, matches and backends. For example, a waiting Pod with `ImagePullBackOff`. |
| `events` | Unambiguous node kind, name, namespace and UID with event type, reason, count and last timestamp. For example, `Warning` and `Failed`. Raw messages are omitted. |
| `rollout` | The linked Rollout from the tree. Workload reference, replicas, pauses, canary steps, phase, observed generations, stable and current hashes, step index, abort state and background analysis reference. An example step has `setWeight` of `20`. |
| `analysis` | The owned current AnalysisRun from the tree. Phase and metric name, phase, counts and dry-run flag, with up to ten recent measurement phases, times and numeric values per metric. |
| `builds` | [Reviewed public workflows](../platform/portal/evidence.ts) only. The browser reads recent runs anonymously. The component, bound repository, image tag and full commit must agree. |
| `history` | Scoped OpenChoreo release snapshots, current binding update, corroborated readiness transition and a verified public production target when available. A snapshot alone cannot establish deployment or identify who promoted it. |
| `metrics` | Latest service CPU and memory samples in a ten-minute window through the signed-in Observer client. Requires native Metrics access to that environment. |
| `requests` | Candidate-specific traffic needs a revision and analysis window. The service measurements lack that detail, so live candidate traffic remains unknown. |

`ready` and `stale` carry data and an observation time. Display the time and a
recovery action for stale data. `empty`, `denied` and `unavailable` carry no
data. Keep credentials, environment values, request bodies, definitions and
raw responses out of URLs, preferences and logs.
