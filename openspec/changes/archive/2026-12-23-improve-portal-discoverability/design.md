# A single portal for finding and starting work

## Integration

Keep OpenChoreo 1.3.3 from [versions.env](../../../../versions.env). Its
[portal factory](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/packages/portal-app/src/createPortalApp.tsx#L41-L56)
accepts frontend features. Register a distinct plugin and reuse the
[Home extensions](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/packages/portal-app/src/components/Home/homeExtensions.tsx#L31-L75)
and native entity routes. Prefer supported extensions, including a Group overview
for managed teams. Keep any necessary change to the
[sidebar](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/packages/portal-app/src/components/Root/PortalNavContent.tsx#L152-L175)
small and test it against the pinned source. Configuration alone cannot add the
journeys. A second site would split sign-in, bookmarks and navigation.

Stage the upstream workspace with its immutable lockfile. Put new source, tooling
and image pins in `versions.env` and verify them before use. Build and test via
`just` without a live cluster or GitHub login. Keep production builds free of test
data. Retain the stock portal as the deployment fallback until a reviewed image
is available. Restoring its image and configuration must preserve the catalogue,
organisation file, Teams link, tunnels and disabled workflow plane.

## Shared module contract

The shell owns `platform/portal/contract.ts`, the registry, routes, authorised data
adapters, shared presentation, test harness, packaging and recipes. Feature modules
export a React component from their own `index.tsx` with these props. The shell
registers only available modules and omits links to absent views.

```ts
export type PortalContext = {
  namespace: string
  project: string
  component: string
  environment: string
}
export type PortalView = 'service' | 'compare' | 'api' | 'history'
  | 'diagnostics' | 'canary' | 'architecture'
export type PortalSource = 'catalogue' | 'component' | 'workload' | 'binding'
  | 'release' | 'route' | 'builds' | 'history' | 'tree' | 'events'
  | 'rollout' | 'analysis' | 'metrics' | 'requests'
export type PortalResult =
  | { state: 'ready' | 'stale', data: unknown, observedAt: string }
  | { state: 'empty' | 'denied' | 'unavailable' }
export type PortalHost = {
  read(source: PortalSource, scope: PortalContext, signal: AbortSignal): Promise<PortalResult>
  href(view: PortalView | 'owner' | 'definition' | 'logs' | 'events' | 'metrics',
       scope: PortalContext): string | undefined
}
export type PortalProps = { context: PortalContext, view: PortalView, host: PortalHost }
```

`services/ServiceView` handles the first four views and `operations/OperationsView`
the last three. Each can render against a fixture host independently. Document the
allowed fields of each source with synthetic examples. Keep source records scoped
to the caller and selection. Use named destinations and validated route parameters
instead of arbitrary URLs or a general proxy. A source without a permitted reader
returns unavailable. Reset views on account or selection changes, cancel pending
reads and reject stale results even if cancellation loses a race.

## Home and Teams

Reuse Backstage favourites where supported. Store only scoped references for
recent visits and last team, with a small limit and a clear action. Check access
on restoration. Caching whole responses would retain private data after a change
of account or permissions. Start each page with a short summary and its primary
action. Give detail on demand, including an accessible alternative to visual cues.

Resolve Group owners and provider references by full entity identity. Use visible
project metadata for purpose when available. Keep managed Groups name-only under
the team tenancy contract. Inferring access or membership from ownership would
confuse the catalogue with authorisation. Keep the paired Teams companion for
reviewed changes under ADR 017, including its existing Support entry.

## Guided setup

Use the existing `osp` naming rules, reserved names and team selection. Check parity
with the CLI using valid and rejected examples. Show the dry run, explain what the
developer will need and link to the guide. Running commands in the portal would
require credentials that belong on the workstation under ADRs 007 and 014.

## Verification

Exercise first visit, returning user, owner links and setup with synthetic data
for two teams. Include withheld permissions, empty teams, delayed reads and an
unavailable companion. Check keyboard navigation, narrow screens and both themes,
then repeat service and diagnostics navigation with each module present and absent.
Verify integration against the pinned portal build and render the fallback separately.
Keep evidence from fixture runs distinct from any later signed-in checks.

## Live acceptance

Keep the normal public image installation under ADR 005. For a lab rehearsal,
relay a tested, content-addressed build through the existing delegated connection,
as in the application rehearsal. Verify its identity before changing just the
Backstage image. Guard the deployment version and restore on a failed rollout.
A full control-plane reinstall would also reconcile unrelated resources. Publishing
an unreviewed build publicly would make a temporary rehearsal externally visible.
The preview is temporary and leaves the public chart default unchanged.
