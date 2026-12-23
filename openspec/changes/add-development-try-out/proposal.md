# Try a development message from the API catalogue

## Why

Product teams and developers want to explore a contract together. The original
Payment receipts Definition shows the source file, and the HTTP console is
unsuitable for a message. A quick test should have an obvious target and give
people something specific to discuss.

## What changes

- Separate purpose and ownership on Overview from a visual contract on
  Definition and development execution on Try Out for OpenAPI and AsyncAPI.
- Give the signed-in receipt API a visual definition, expandable operation and
  fields, the original source on demand and a dedicated Try Out tab.
- Let a caller edit a synthetic example, validate it without sending, run a
  development-only test and copy a concise example or result to share.
- Pin native OpenAPI and GraphQL execution to the verified development
  gateway, regardless of the service environment or contract server list.
- Enforce the receipt destination outside the browser. Protect existing
  work and label exactly what was observed.

## Capabilities

### Modified capabilities

- `portal-services` adds a dedicated message console alongside HTTP documentation.
- `queue-messaging` adds an isolated runner for synthetic development receipts.
- `team-tenancy` recognises only its narrow Backstage access policy.

## Impact

Limit the action to the reviewed Payments development example. No queue
administration, arbitrary destinations, live payload browsing, real customer data,
message history, production traffic or new public ingress. Preserve read-only
documentation when execution is unavailable.
