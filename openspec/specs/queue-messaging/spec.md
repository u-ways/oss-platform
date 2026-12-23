# queue-messaging Specification

## Purpose

Demonstrate a private development queue owned by Platform and used by an
application in the Payments project, with a verifiable boundary between them.

## Requirements

### Requirement: A private Platform queue

Platform SHALL provide one bounded, persistent work queue in development. It
MUST allow only the intended Payments development clients and necessary
operator access. Clients MUST authenticate with separate least-privilege
identities. No application SHALL receive administrative credentials.

#### Scenario: Reconcile the intended development cells

- **WHEN** the operator previews and applies the same configuration twice
- **THEN** the preview makes no changes and the second apply retains the same
  queue, consumer, pending messages and credentials
- **AND** no public listener, broad ingress rule or resource in another environment is added

#### Scenario: Deny unintended access

- **WHEN** a client in an unrelated cell, a client from another environment or an unauthorised workload attempts to connect
- **THEN** it cannot use the queue
- **AND** the publisher cannot claim work, the worker cannot submit requests
  and neither identity can provision a stream or consumer

#### Scenario: Missing or conflicting targets

- **WHEN** a target cell is missing, ambiguous or belongs to another owner
- **THEN** the operation stops before changing infrastructure or disclosing credentials

### Requirement: A receipt survives a worker interruption

The Payments example SHALL submit a synthetic receipt request to
`payments.receipt.requested.v1` and process it using a durable consumer. The
publisher MUST distinguish confirmed storage from failure or uncertainty.
The worker MUST validate payloads, make processing idempotent by request ID
and acknowledge success only after completing the work.

#### Scenario: Queue while the worker is away

- **WHEN** a valid request is accepted with no worker running and the worker starts within retention
- **THEN** the same request ID is processed and acknowledged and no work for it remains pending

#### Scenario: A worker stops before acknowledgement

- **WHEN** the worker finishes processing and stops without acknowledging
- **THEN** the broker redelivers the request and the replacement worker acknowledges it without duplicating the result

#### Scenario: Invalid requests and limits

- **WHEN** a malformed payload arrives or the queue cannot accept more work
- **THEN** the example reports the appropriate failure without false success, infinite retries or logging the message body or credentials
- **AND** capacity pressure does not silently discard previously accepted work

### Requirement: Repeatable proof and safe removal

The platform SHALL provide an isolated real-broker proof and a read-only
verification path. Lab changes MUST use delegated recipes. Removal MUST be
scoped to owned resources and protect stored work.

#### Scenario: Verify and roll back

- **WHEN** the operator verifies the installation and previews removal with pending work
- **THEN** neither action changes the queue
- **AND** ordinary removal refuses to discard pending work or delete foreign resources
- **AND** after draining, the example can be withdrawn without changing teams,
  other releases, the stock portal or unrelated network policies

#### Scenario: A completed client changes revision during cleanup

- **WHEN** removal of a finished client conflicts with a late Pod status update
- **THEN** the operator retries cleanup once with the current revision of that
  same finished Pod, without resubmitting the request or rerunning the worker
- **AND** a replacement Pod is never deleted

### Requirement: An isolated development delivery

The platform SHALL provide an optional runner for synthetic receipts only in the
verified Payments development cell. It MUST use a private, loopback-only broker
and the reviewed contract. It MUST NOT share credentials, subscriptions, pending
work or result storage with the deployed receipt example.

#### Scenario: Send and process a valid example

- **WHEN** the authorised portal submits a bounded example with the expected contract digest
- **THEN** the runner publishes to the fixed channel and returns the development result
  only after a matching broker sequence, worker result and acknowledgement
- **AND** an incorrect digest, altered destination or invalid example cannot publish

#### Scenario: Manage the runner separately

- **WHEN** the operator previews, installs, verifies or removes the runner
- **THEN** preview and verification make no writes and reinstallation keeps matching objects
- **AND** missing or ambiguous cells, foreign objects and unsafe access stop installation
- **AND** the queue cannot be withdrawn while the runner is installed
- **AND** runner removal leaves the queue, catalogue registrations and stored work alone

### Requirement: Declare the receipt client source

The two Payments client Components SHALL record the shared GitHub repository
and source file. An existing equivalent installation MAY receive only the
missing source annotations with its observed revision guarded.

#### Scenario: Upgrade a previously registered client

- **WHEN** the operator previews and applies the change to a matching installation
- **THEN** only missing source annotations on the two managed clients are added
- **AND** a conflicting source or foreign registration is refused
- **AND** subsequent plans leave the clients, broker and existing work unchanged
