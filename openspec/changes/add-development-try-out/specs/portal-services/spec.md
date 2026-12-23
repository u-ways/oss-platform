## ADDED Requirements

### Requirement: Explore a message in a product discussion

A permitted caller SHALL be able to inspect a readable AsyncAPI operation,
its sender, receiver, address, example and required fields. The portal SHALL
retain access to the exact reviewed source and provide a distinct Try Out tab.

#### Scenario: Explain the contract

- **WHEN** a user opens Payment receipts and selects Definition
- **THEN** the operation and fields are readable without parsing source
- **AND** the original document and the development console are reachable by keyboard

#### Scenario: Prepare without sending

- **WHEN** the caller edits or resets a synthetic example, copies it or follows a shared link
- **THEN** the portal sends no message, shows field errors for invalid data and offers
  a copyable valid example without placing sensitive data in URLs or storage

### Requirement: Run a synthetic message only in development

The portal SHALL support an explicit, authenticated development run for the
approved receipt contract. The server MUST authorise and validate each request,
fix its destination independently of the browser and reject attempts to alter it.
The browser MUST NOT connect to the broker or receive broker credentials.

#### Scenario: Run once

- **WHEN** an authorised caller submits a valid synthetic message
- **THEN** the service transmits only that message to the development target
  and returns a bounded result tied to its ID, suitable for copying
- **AND** the result distinguishes broker acceptance from observed processing
- **AND** no other pending work is consumed or discarded

#### Scenario: Reject unsafe submissions

- **WHEN** the caller is unauthorised, the contract changed, an extra target or
  invalid field was supplied, or development cannot be established
- **THEN** the test fails without falling back to another environment
- **AND** opening a staging or production service cannot direct a test to that service

#### Scenario: Preserve trustworthy results

- **WHEN** a request is in progress, times out or the caller changes
- **THEN** the page prevents double submission, makes uncertainty explicit,
  never retries automatically and clears stale results on context changes
- **AND** an unavailable runner leaves documentation and local validation usable
