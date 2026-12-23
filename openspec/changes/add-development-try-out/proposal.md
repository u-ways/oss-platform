# Try a development message from the API catalogue

## Why

Product teams and developers want to explore a contract together. The original
Payment receipts Definition shows the source file, and the HTTP console is
unsuitable for a message. A quick test should have an obvious target and give
people something specific to discuss.

## What changes

- Give the signed-in receipt API a visual definition, expandable operation and
  fields, the original source on demand and a dedicated Try Out tab.
- Let a caller edit a synthetic example, validate it without sending, run a
  development-only test and copy a concise example or result to share.
- Enforce the development destination outside the browser. Protect existing
  work and label exactly what was observed.

## Capabilities

### Modified capabilities

- `portal-services` adds a dedicated message console alongside HTTP documentation.

## Impact

Limit the action to the reviewed Payments development example. No queue
administration, arbitrary destinations, live payload browsing, real customer data,
message history, production traffic or new public ingress. Preserve read-only
documentation when execution is unavailable.
