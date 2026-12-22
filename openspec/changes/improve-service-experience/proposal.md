# Follow a service from source to deployment

## Why

A developer looking at `osp-smoke-api` can find its component and API in the catalogue.
It takes several other views to find the build, see what changed between environments
and work out which API definition applies. Two releases can use the same image and
still carry different endpoint schemas.

## What changes

Give each service a read-only overview, a comparison across environments, API examples
for the selected route and a history linking commits, builds, promotions and rollbacks.
Show where the evidence comes from and which details are unavailable.

## Capabilities

### New capabilities

- `portal-services` connects these views for one service in the signed-in portal.

## Impact

The service module owns `platform/portal/services/`, `tests/portal/services/` and
`docs/portal-services.md`. It uses the shared portal shell. Shared navigation, detailed
troubleshooting, canary status and architecture views belong to the other portal changes.
This change adds no build, deployment or API execution path and changes no permissions.
