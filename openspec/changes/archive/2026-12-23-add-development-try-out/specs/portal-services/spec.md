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

### Requirement: Restrict native HTTP Try Out to development

The native OpenAPI and GraphQL consoles SHALL target only the uniquely
verified external development gateway for the selected provider and endpoint.
The portal MUST retain documentation when execution is unavailable. Environment
selection, a definition's server settings and redirects MUST NOT retarget a run.

#### Scenario: A developer opens a production API link

- **WHEN** the service view links to a registered API with multiple environments
- **THEN** Try Out shows only Development and uses the verified development endpoint
- **AND** an operation-level server override or redirect cannot send traffic to another environment

#### Scenario: No confirmed public development route

- **WHEN** the development binding is inaccessible, missing, ambiguous or lacks
  a verified serving path for this API
- **THEN** Try Out explains the missing target without enabling execution
- **AND** the Definition tab remains available under the caller's normal permissions

### Requirement: Return to a discussion

A same-page access check SHALL preserve a valid synthetic example and completed
result in memory for the same authorised user. No automatic resend is permitted.

#### Scenario: Switch to a team chat and return

- **WHEN** a developer switches tabs to discuss a request and returns
- **THEN** the same example and any completed result are available after access is rechecked
- **AND** a different user cannot see the earlier request or its result

### Requirement: One purpose per API tab

The enhanced portal SHALL give OpenAPI and the supported AsyncAPI entry
consistent, distinct Overview, Definition and Try Out tabs. The context
needed to identify an operation MAY follow the user into Try Out.

#### Scenario: Find the right people

- **WHEN** a caller opens Overview
- **THEN** it describes the purpose, owner and visible provider and consumer
  relationships, including a declared broker where relevant
- **AND** no operation reference, payload, source or execution form is repeated here

#### Scenario: Understand the registered contract

- **WHEN** the caller opens Definition for a supported contract
- **THEN** they can inspect labelled operations, fields, constraints and examples
  or responses as applicable and expand the original source
- **AND** the page offers a route to Try Out without a sender, relationship
  directory, live request controls or a requirement for a deployment
- **AND** an unsupported document remains readable as source under existing access controls

#### Scenario: Test in development

- **WHEN** the caller opens Try Out
- **THEN** they see the development boundary and the controls needed to choose
  an operation, supply input and inspect the result
- **AND** ownership, source and standalone schema reference sections stay on
  their respective tabs and merely visiting never submits an operation

### Requirement: Identify the target before testing

Try Out SHALL show a compact, copyable development destination before a
request and identify the release or queue behind it, without a target selector.

#### Scenario: Compare test destinations

- **WHEN** a caller opens the HTTP console
- **THEN** they see the verified gateway URL, service, endpoint and bound release
- **AND** the message console shows the reviewed subject, isolated broker,
  stream and consumer with the acknowledgement behaviour
- **AND** copying a URL or subject makes no request and exposes no credentials

### Requirement: Describe the API in the catalogue

The Payments catalogue entry SHALL use the reviewed AsyncAPI title and
description as its Backstage metadata on every full import.

#### Scenario: Browse all APIs

- **WHEN** a permitted caller opens All APIs after an import
- **THEN** the Payment receipts row shows the contract description
- **AND** a refresh replaces stale or missing text without a second entry

### Requirement: Find source inside a shared repository

The portal SHALL link from an authorised service on its team page and
from Source and build to its recorded source file when a validated GitHub
repository and matching file location are available. The link MUST be
labelled as source and MUST NOT imply a bound release or successful build.

#### Scenario: Inspect either receipt client

- **WHEN** a caller views the Payments publisher or worker
- **THEN** they can open the shared receipt implementation on GitHub and
  distinguish the publisher and worker entry points
- **AND** an unbound client retains its source link without invented build evidence

#### Scenario: Withhold unsafe or inaccessible source

- **WHEN** access is denied or the file location is malformed or disagrees with repository evidence
- **THEN** the portal shows no unverified file link
- **AND** a service without a file location keeps its existing repository behaviour
