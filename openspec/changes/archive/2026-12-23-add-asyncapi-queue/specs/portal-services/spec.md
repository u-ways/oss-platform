## ADDED Requirements

### Requirement: Discover the application contract alongside HTTP APIs

The portal SHALL publish a validated, application-owned AsyncAPI 3.0.0
document as one Backstage API of type `asyncapi` with its real owner, project,
provider and consumer. It MUST preserve current visibility checks, distinguish
broker ownership from contract ownership and require no synthetic endpoint.

#### Scenario: Follow the Payments example

- **WHEN** an authorised developer opens APIs or the Payments team
- **THEN** Payment receipts appears once alongside existing APIs with owner
  `group:default/team-payments`, the Payments publisher and its receiving worker
- **AND** the visible components link back to the same API without duplicate
  catalogue entries, missing owner warnings or invented HTTP listeners
- **AND** the Platform broker appears as a declared dependency where authorised

#### Scenario: Update or withdraw a contract

- **WHEN** the reviewed application document changes and is published again
- **THEN** the same API reference resolves to the new definition
- **AND** withdrawing the example removes only its API and added relationships

#### Scenario: Refuse a misleading contract

- **WHEN** validation encounters an unsupported version, remote reference,
  invalid example, mismatched owner, ambiguous component or colliding entity
- **THEN** publication fails clearly without replacing an existing entity or making an external request

### Requirement: Read a message without connecting to the broker

The portal SHALL present the declared channel, operation direction from the
documented application's perspective, message schema, version and a copyable
synthetic example. It MUST preserve the definition, service context and HTTP
journey, honour caller visibility and separate documentation from runtime evidence.

#### Scenario: Inspect the request using the keyboard

- **WHEN** the developer opens Payment receipts, expands the schema and copies the example
- **THEN** the example validates against the displayed schema, the publisher sends
  and the worker receives, and the user can return to the selected service
- **AND** the browser neither contacts the broker nor offers HTTP Try Out for this API
- **AND** the page exposes no credentials, live payloads or unverified claims of delivery

#### Scenario: Restrict data on a change of context

- **WHEN** the developer switches account, team, service or environment or a related entity is inaccessible
- **THEN** stale or unauthorised details are absent and an unavailable relationship is not rendered as a broken link
- **AND** accessible documentation is labelled as declared information even when no deployment can be verified

#### Scenario: Keep HTTP behaviour

- **WHEN** the developer returns to the existing smoke API
- **THEN** its HTTP operations, observed route checks, definition and native Try Out still work

#### Scenario: Enforce access to the receipt contract at the catalogue

- **WHEN** the caller lacks access to the publishing Component
- **THEN** neither a catalogue listing nor an individual read returns the receipt API
- **AND** the visibility of other APIs is unchanged
