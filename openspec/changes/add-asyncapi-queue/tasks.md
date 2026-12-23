See the [local results and remaining lab checks](evidence.md).

## 1. Prove the integration points

- [x] 1.1 Render a minimal broker and access grant for the two development
  cells. Verify the supported storage, client identity, discovery and ownership
  model against the pinned platform. Record the chosen pins and any ADR needed.
- [x] 1.2 Prove a single API, owner and both directions of the component
  relationships against the pinned catalogue integration. Test an endpoint-free
  worker and a denied relation before building the UI.

## 2. Deliver one queue and its example

- [x] 2.1 Add the private broker, bounded stream, durable consumer, scoped
  policies and credentials. Test isolation, ambiguous targets, reapply and rollback.
- [x] 2.2 Add the Payments example with one contract, publisher and worker.
  Validate the contract, payloads, examples and unsupported inputs offline.
- [x] 2.3 Prove offline-worker delivery, failure before acknowledgement,
  idempotent redelivery, limits and role separation against a disposable broker.

## 3. Complete the developer journey

- [x] 3.1 Publish and reconcile the reviewed contract. Test ownership, updates,
  conflicts, removal and visibility without changing existing Components' identity.
- [x] 3.2 Link APIs, Teams, services and Architecture. Show a compact message
  view and source. Exercise keyboard use, denied reads and OpenAPI regressions
  in offline and compiled browser tests.
- [x] 3.3 Wire offline checks into `just check`. Document installation, safe
  removal, limits and a short walkthrough. Verify the complete path and record
  which checks ran against real systems and which used fixtures.

## 4. Live acceptance

- [ ] 4.1 Handle a late status update during client cleanup and test that
  replacement Pods stay untouched. Verify delivery, withdrawal, catalogue
  relationships and the signed-in browser journey in the development lab.
