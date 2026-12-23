# portal-services Specification

## Purpose

Help developers trace a service from source to deployment, compare releases
across environments and use the API definition for the selected release.

## Requirements

### Requirement: Service overview

The portal SHALL show the selected service's owning team, repository, external CI,
deployed commit and image, release and observed status. It SHALL link to available
source, build, owner, API, comparison, history and operational details. All service
views SHALL use the caller's permissions and retain the namespace, project, component
and environment across navigation. They MUST NOT change platform state.

#### Scenario: The catalogue omits the repository

- **WHEN** the Payments component has `github.com/project-slug: u-ways/osp-smoke-api`
  but its catalogue entity lacks the annotation
- **THEN** the overview links to that repository and its Actions page and to
  `group:default/team-payments` from the service's owner
- **AND** only a run matching the deployed repository and full commit can supply
  that build's result, even when a newer run succeeded

#### Scenario: The source is uncertain

- **WHEN** the repository identity is missing, invalid or conflicts with the
  selected release's recorded source
- **THEN** the overview explains the gap and withholds unverified links and build results

#### Scenario: The caller switches teams

- **WHEN** a developer switches to a same-named component in another project while
  an earlier request is pending and the new request is denied
- **THEN** the portal shows the access limitation without data or links from the
  previous selection, even after the first request completes

### Requirement: Compare releases across environments

The portal SHALL compare the selected service's development, staging and production
bindings, release identities, source commits, images, API definitions and configuration
changes. It MUST hide secret and environment values and distinguish the recorded
production target from observed deployment state.

#### Scenario: Only the schema changed

- **WHEN** development and production releases have the same image and commit and
  only development includes an OpenAPI definition
- **THEN** the comparison shows both release names, the unchanged build and the
  added schema without reporting an image change

#### Scenario: A binding is absent and production uses a Rollout

- **WHEN** staging has no binding and a healthy production Rollout references
  a Deployment with zero replicas
- **THEN** staging is unbound and production is healthy with a link to Rollout details
- **AND** if Rollout data becomes unavailable the production health is unknown

#### Scenario: Configuration differs

- **WHEN** two authorised releases differ in an environment override
- **THEN** the comparison identifies the changed setting without showing either value

### Requirement: Explore a service API

The portal SHALL show the endpoint's operations, parameters, authentication requirements
and copyable request examples, retaining the native API view and Try Out. It SHALL distinguish
the registered definition from the selected release's definition. Examples MUST use
only the selected endpoint's observed external gateway host and serving path on the
registered applications port. The explorer MUST NOT execute requests or handle tokens.

#### Scenario: Public and protected routes

- **WHEN** the selected release describes public `GET /health` and protected
  `GET /greetings/{name}` operations on the same external endpoint
- **THEN** the developer can copy an anonymous health request and a
  `GET /greetings/capstone` example with a bearer token placeholder, each
  including the serving prefix once
- **AND** opening the view or copying an example sends no request to the application

#### Scenario: The published definition is newer than production

- **WHEN** the catalogue has a definition but the selected production release lacks one
- **THEN** the portal links to the registered definition and explains the missing
  release schema without claiming its operations are deployed

#### Scenario: No trusted route is available

- **WHEN** the route is absent, ambiguous or outside the registered applications
  gateway, even if the schema supplies a server URL
- **THEN** the definition stays readable and the portal withholds runnable examples
  with a reason

### Requirement: Service history

The portal SHALL order authorised commits, CI builds, promotions and rollbacks by
event time, showing the source, relevant environment, outcome and matching release
or commit where known. It SHALL attribute each event only to an actor recorded for
that action and mark gaps in the available history.

#### Scenario: A promoted release rolls back

- **WHEN** a commit has a successful build, an audited production promotion and
  an observed automatic rollback
- **THEN** the timeline connects the four events, identifies the recorded promoter
  and distinguishes the automatic recovery from a manual rollback

#### Scenario: History is incomplete

- **WHEN** a binding change lacks an actor and a Git release record has no matching
  deployment event
- **THEN** the actor is unknown, the Git record remains a recorded target and
  the timeline makes no claim that the change went live

### Requirement: Evidence from permitted sources

The production host SHALL read the caller's scoped release history and corroborate
builds for explicitly approved public workflows. It MUST keep private identifiers,
credentials, request bodies and release selections out of external requests.

#### Scenario: Public build for the deployed commit

- **WHEN** the authorised component, bound release and image agree with a reviewed
  public workflow and commit
- **THEN** the browser can fetch that workflow's public runs anonymously without a
  referrer and show a matching run, keeping newer unrelated runs out of the result
- **AND** missing approval or conflicting identity prevents the external request

#### Scenario: History without audit access

- **WHEN** a permitted release snapshot and binding transition are available but
  audit events or build status cannot be read
- **THEN** the history still shows the dated records with their sources, leaves
  unknown actions and actors unassigned and makes the gap visible

#### Scenario: Corroborate the public production target

- **WHEN** a caller with verified production access opens the comparison for an
  approved public service with a reviewed production record
- **THEN** the portal reads the public record at a specific revision, checks the
  binding identity and compares its dated target with the selected production binding
- **AND** an inaccessible, malformed or inconsistent Git record leaves the other
  history intact and cannot expose any override values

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
