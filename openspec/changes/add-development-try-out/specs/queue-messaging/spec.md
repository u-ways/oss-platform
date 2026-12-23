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
