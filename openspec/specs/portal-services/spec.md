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
