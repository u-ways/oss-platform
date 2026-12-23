# portal-discovery Specification

## Purpose

Help developers find their teams, projects and services in the signed-in portal,
return to recent work and preview the steps to create a service.

## Requirements

### Requirement: A useful first visit and return

Home SHALL offer the signed-in developer projects they may read, shortcuts to favourite
and recent services, recent deployments with their environment and observed state, and
actions to find a team or start a service. Favourites, last team and recent destinations
SHALL be personal, removable and rechecked against current access before display.

#### Scenario: First visit

- **WHEN** a developer with access to Payments has no saved history
- **THEN** Home offers a route to Payments, Find a team and Create a service
- **AND** an empty recent list has a useful first action rather than sample activity

#### Scenario: Return to a service

- **WHEN** a developer selects Payments, favourites `osp-smoke-api`, visits its staging
  deployment and returns to Home after reload
- **THEN** the saved team and favourite are available, the recent destination retains
  staging and the developer can remove the favourite and clear their history

#### Scenario: Access changes on a shared workstation

- **WHEN** the account changes, a team disappears or a previously saved resource is forbidden
- **THEN** stale preferences and late responses reveal no restricted name, count, URL or status
- **AND** an authorised destination can still be selected

### Requirement: Team overview and access

The portal SHALL expose Teams in primary navigation. The team directory and existing
managed Group owner links SHALL lead to the same useful overview, with the team name,
purpose when available, and navigable authorised projects, services and APIs. The page
SHALL distinguish ownership, requesting access and managing teams. It MUST preserve
the existing paired Teams view, its Support entry and its review rules.

#### Scenario: Open an owner from an API

- **WHEN** a developer follows `group:default/team-payments` from the smoke API
- **THEN** they see the Payments project, `osp-smoke-api` and its HTTP API when visible
  and can open each in one action
- **AND** following the team from the directory shows the same resources, without
  duplicating an API discovered through its provider

#### Scenario: A team with no services

- **WHEN** an authorised team has no services
- **THEN** the page states that there are no services and offers the guided setup
- **AND** a failed or denied listing never presents that state as a confirmed empty team

#### Scenario: Request access or manage the team

- **WHEN** a developer chooses how to get access
- **THEN** the portal explains the reviewed membership change for the corresponding
  `teams/<name>.yaml` and its publication, without exposing member lists or granting access
- **AND** Manage teams opens the existing workstation companion without any credential
  or pairing value, with guidance for starting it if it is unavailable

### Requirement: Guided service setup and CLI parity

The portal SHALL guide the developer through selecting a team, naming an app, reviewing
prerequisites and previewing the existing `osp` golden path. Supported journeys SHALL
offer a copyable, scoped read-only or dry-run equivalent. The page MUST never run shell
commands, send credentials, claim command success from copying, or create resources.

#### Scenario: Preview a service

- **WHEN** the developer selects Payments and enters the valid name `orders-api`
- **THEN** they can copy `just run-osp app create orders-api --team payments --dry-run`
  and see the expected repository, external CI, registration and development steps
- **AND** prerequisites include the user's logins and tunnel, a link to the existing
  creation guide and a route back to the resulting service when it becomes visible

#### Scenario: Continue in the terminal

- **WHEN** a developer views apps for Payments or checks workstation prerequisites
- **THEN** they can copy `just run-osp app list --team payments` or
  `just run-osp doctor` respectively
- **AND** the portal offers no invented command for a view without a CLI equivalent

#### Scenario: Safe commands

- **WHEN** a name or team is invalid, reserved, unknown or contains shell syntax
- **THEN** the portal identifies the invalid field and offers no unsafe command
- **AND** a failed clipboard write leaves valid command text selectable and reports failure

### Requirement: Shared context and accessible recovery

Portal views SHALL keep namespace, project, component and selected environment on
navigation between related pages, refresh and back navigation where applicable.
Actions SHALL use the caller's access. Secrets and private content MUST NOT enter
URLs, history or preferences. A summary SHALL lead with the current state and a useful
next step. Details SHALL be available on demand.

#### Scenario: Same component name in two namespaces

- **WHEN** the user opens a service in staging, follows its diagnostic link, returns and
  switches to an identically named service under another team
- **THEN** the first journey preserves its scope and the switch clears incompatible
  selections and data, including any response that arrives after the switch

#### Scenario: Partial information

- **WHEN** a section is loading, empty, stale, forbidden or unavailable
- **THEN** each state has a distinct text label, last observation time where relevant
  and a safe next step, while unrelated sections continue to work
- **AND** unavailable integrations never appear as successful checks or broken links

#### Scenario: Accessible compact layout

- **WHEN** the developer uses a keyboard at 320 px and desktop widths in both themes
- **THEN** all primary journeys work with visible focus, labelled controls, meaningful
  reading order and status text independent of colour, without clipped actions or
  page-wide horizontal scrolling

### Requirement: Preserve the existing portal

The new views SHALL run in the authenticated OpenChoreo portal. The integration MUST
preserve sign-in, the catalogue, existing bookmarks, API definition and Try Out tabs,
templates and the paired Teams journey. Operators SHALL have a documented route back
to the stock portal that leaves team and application data unchanged.

#### Scenario: Integrate or remove an optional view

- **WHEN** the portal runs with either specialist module absent
- **THEN** Home, Teams and existing entity links still work, without dead actions
- **AND** when both modules are present the selected service opens the corresponding
  views without a second sign-in or duplicate navigation entries

#### Scenario: Prove compatibility

- **WHEN** the pinned integration and its fallback are rendered and exercised
- **THEN** existing URLs still resolve, the organisation file and stock catalogue
  locations remain configured, and workflow-plane builds remain disabled

### Requirement: Reversible live portal preview

The workstation SHALL identify a tested portal build by its content tag and Docker
image ID. A delegated lab preview SHALL verify the image in the node and change
only the Backstage container image. A failed preview MUST restore the previous
image if the preview still owns the change. Stock restoration MUST be explicit,
idempotent and preserve application releases, catalogue and permissions.

#### Scenario: Preview and restore

- **WHEN** a local tested build matches its receipt, transferred image and node image
- **THEN** the recipe switches the portal, checks rollout and HTTP readiness, and
  allows the operator to restore the public stock frontend without rebuilding

#### Scenario: Guard against the wrong image or deployment

- **WHEN** an image check fails or the deployment changes concurrently
- **THEN** the preview refuses to overwrite it and reports the failed check
- **AND** after a rollout failure the recipe attempts a guarded restoration and
  reports its outcome
