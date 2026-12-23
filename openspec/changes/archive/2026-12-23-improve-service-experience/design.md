# Service views

## Use the caller's context

Export `ServiceView` from `platform/portal/services/index.tsx` using the shared module
contract in the design for `improve-portal-discoverability`.
Accept `{namespace, project, component, environment}` from the shared shell and use its
authorised reads and link builders (ADR 014). Scope results to the caller and selection. Discard
late responses after a switch. A component name alone can select another team's service.
Use fixtures with the same interface so the module can be tested before shell integration.
The shell owns the build, navigation, registry, design, accessibility and `just` integration.

## Follow the deployed build

OpenChoreo 1.3.3 and Argo Rollouts 1.10.2 remain pinned in [versions.env](../../../../versions.env). The portal
Group identifies the owner (ADR 015). Use the Component's `github.com/project-slug`
when the catalogue omits it. Check the bound release's `workload.source.repository`
and commit for historical links. Only form links for validated GitHub repository
identities. Conflicting evidence needs an explanation before offering a link.

Keep builds in external CI (ADR 007). Match a run to the repository and full commit
of the deployed image. The latest run on the branch can describe unshipped code.
Where only a repository is known, link to its Actions page and leave the build result
unknown. This needs no GitHub credentials on the server.

## Compare bound snapshots

Read each authorised ReleaseBinding and its ComponentRelease. Compare image, source,
endpoint schema and permitted configuration differences separately. In the Payments
example, development release `osp-smoke-api-6484c6f687` adds the OpenAPI document to
the same image as [`osp-smoke-api-796979fd89`](../../../../releases/team-payments/osp-smoke-api/production.yaml).
Image comparison alone misses the change.
The current Workload describes registration, so it cannot establish what reached production.
Keep the Git production record separate from live state. Follow ADR 011 for production
health and link to the operational view for Rollout detail.

## Keep API examples local

Open the native API page for the published definition and its existing Try Out facility.
For environment examples, prefer the bound schema and use only the observed external
route for that endpoint and the `apps` entry in [ports.tsv](../../../../platform/foundation/ports.tsv) (ADR 004).
OpenAPI server URLs can point elsewhere. A new request executor would require another
credential path. Copyable examples use placeholders and leave execution to the developer.

## Preserve evidence in the history

Join commits, build runs, binding changes and Rollout events by their recorded identities.
Keep the source link and event timestamp. A Git change records intent, and only an observed
deployment event establishes promotion or rollback. Neither the commit author nor the team
owner establishes who promoted a release. Avoid inferring missing events from the order of
snapshot names or adding a separate event store.

## Live evidence

Use the signed-in component release list and current binding as dated observations.
A release creation time cannot establish a promotion. Allow only a reviewed public
repository, component and workflow tuple for browser access to public workflow runs.
The first mapping is [Payments CI](https://github.com/u-ways/osp-smoke-api/blob/c515bbd90da60f870fb310b3e4a933014a309955/.github/workflows/CI.yml).
Match full commits locally to avoid sending release identities. Never forward the
portal session. For other repositories and rate limits retain verified Actions links.

Read the reviewed public production file at the latest main commit for that path.
Validate the object kind, namespace, owner, name and environment. Project only its
target release and Git timestamp. A copy embedded at build time would become stale.
Keep public paths fixed in the reviewed mapping and check caller access first.

The gateway can reject the dedicated metrics match while serving the application.
The pinned [kgateway translator](https://github.com/kgateway-dev/kgateway/blob/c2af2887b3c54cb00cb999711c2200cbb892fc60/pkg/kgateway/translator/irtranslator/route.go#L266-L340)
reports replacements per match. Require the exact rejected metrics pattern and
a separate valid serving rule for that exception. Other rejections remain blocked.
