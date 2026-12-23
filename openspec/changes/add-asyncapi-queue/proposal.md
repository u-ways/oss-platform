# Follow a queued payment receipt from Platform to Payments

## Why

A developer can inspect an HTTP request in the portal. They cannot tell what to
send to a queue, who handles it or who operates the broker. A worker can have
no incoming HTTP endpoint at all.

## What changes

- Platform operates one private development queue. Payments owns the receipt
  contract and two small example applications in its existing project.
- A publisher requests one synthetic receipt. A worker can be offline when the
  request arrives, resume and acknowledge the work. Nobody sends a real receipt.
- Find **Payment receipts** beside the HTTP APIs, follow both components and
  their owners, and inspect an example message and its schema without credentials.
- Verify the path with a real broker, a catalogue check and a browser journey.

## Capabilities

### New capabilities

- `queue-messaging` covers one bounded, development-only queue, a separate
  client project, isolation and a repeatable proof.

### Modified capabilities

- `portal-services` adds an application-owned AsyncAPI contract and a read-only
  message view to the existing signed-in catalogue and service journey.
- `team-tenancy` verification recognises the exact operator-owned broker
  grant. The project type, default deny and teams' permissions stay unchanged.

## Impact and limits

The example lives in an application directory with its own source, contract and
tests. Reuse the current Platform and Payments teams. Keep existing HTTP APIs,
the smoke application, project roles and production releases intact. No public
broker, production service, high availability, streaming platform, self-service
queue provisioning, browser publishing or generic worker scaffolding.

See [AsyncAPI 3.0.0](https://www.asyncapi.com/docs/reference/specification/v3.0.0),
[Backstage API entities](https://backstage.io/docs/features/software-catalog/descriptor-format/#kind-api)
and the [JetStream work queue example](https://examples.nats.io/examples/jetstream/workqueue-stream/go).
