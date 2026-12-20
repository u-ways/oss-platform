# Offer team creation and removal through one Teams API

## Why

The current demo repairs a label on a seeded team. A developer cannot start in the portal,
create an empty team and follow it through reconciliation and cleanup in the CLI.

## What changes

- Serve a paired Teams view from a workstation, linked from the existing portal.
- Share create, live list and confirmed delete between that view and `osp`. Keep the
  default list offline and every ordinary team change subject to review.
- Propose a limited exception for one reviewed, disposable lab team and its inverse.
  Recheck the whole snapshot in one delegated operation. Only the existing controller
  can change the team's objects.
- Trace both clients' rehearsals separately, including identity, timing and final absence.

## Capabilities

### Modified capabilities

- `team-tenancy` covers the local API, validation, safe publication and observed status.
- `osp-cli` extends the command surface and JSON contract.
- `platform-core` supplies a Teams link through the pinned portal configuration.
- `capstone-demo` guides the presenter and checks redacted evidence.

## Impact

The change uses the existing workstation checkout, server recipes, team schema,
controller, chart values and proof catalogue. No new service runs in the cluster.
Membership, quotas, app delivery, group synchronisation, drift tests and bulk removal
are outside the change.
