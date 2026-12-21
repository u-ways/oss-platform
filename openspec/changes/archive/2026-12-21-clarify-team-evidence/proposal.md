# Clarify team publication and lifecycle evidence

## Why

A missing namespace can be an unpublished request. Some troubleshooting hints suggest
publishing the entire working tree immediately. The capstone also conflates the start of
namespace deletion with the end of cleanup.

## What changes

- Direct developers to check live status and follow reviewed publication from updated
  `main`. Keep the authorised lab rehearsal separate.
- Explain how the signed-in portal, the local Teams view and the CLI share one request.
- Align the demo, proof catalogue and masterplan with the existing checks and timings.

## Capabilities

### Modified capabilities

- `osp-cli` gives safe guidance for a missing team or membership.
- `team-tenancy` distinguishes new requests from reconciliation and guarded removal.
- `capstone-demo` distinguishes tunnel checks from local pairing and deletion from final absence.

## Impact

Only guidance, CLI messages, tests and documentation change. The API, controller,
permissions, deadlines, rubric scores and historical evidence stay as they are.
