# Investigate a service in its environment

## Why

A developer can see a failed release without knowing which resource to inspect. In
production the portal can even report Suspended while four pods are ready. The
[primary Deployment is deliberately parked](../../../../docs/adr/011-ship-production-as-a-canary-through-workloadref.md).
The developer needs to see what is running, what failed and where to look next without
having to find the same component again in each tool.

## What changes

- Carry the service and environment into debugging. Lead with one current failure,
  its evidence and a practical next check.
- Explain the canary step, stable and candidate replicas, analysis and rollback.
  Make clear when traffic or recovery cannot be confirmed.
- Let developers follow declared relationships and compare them with resources
  observed in that environment. Show the source of each relationship.

## Capabilities

### New capabilities

- `portal-operations` gives developers read-only diagnostics, rollout status and
  architecture exploration for a selected service.

## Impact

The operations module uses the portal's signed-in access and the service's release links.
It adds tests and a guide. It changes no permissions, policies, deployment actions,
telemetry collection or dashboard access.
