## ADDED Requirements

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
