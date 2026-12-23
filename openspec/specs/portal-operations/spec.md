# portal-operations Specification

## Purpose

Help a developer investigate a selected service, understand a production canary and
trace declared relationships to the resources visible in that environment.

## Requirements

### Requirement: Investigation stays within the selected service

The portal SHALL carry namespace, project, component and environment through each
investigation. It SHALL use only reads authorised for the signed-in user, identify
each source and observation time, and distinguish missing evidence from good health.
It MUST NOT use privileged credentials, expose sensitive payloads or change platform state.

#### Scenario: The selection is unknown or ambiguous

- **WHEN** a link lacks an environment or cannot resolve to one authorised service
- **THEN** the portal asks for a valid selection before reading operational detail
  and shows no data from a default or similarly named service.

#### Scenario: A previous request finishes late

- **WHEN** the user changes account or environment while a request is pending
- **THEN** previous details disappear and the late reply cannot repopulate the view.

#### Scenario: Access is refused

- **WHEN** a source denies access
- **THEN** the affected view explains how to check access without revealing protected
  details, reusing earlier results or retrying with broader access.

#### Scenario: A source is unreachable

- **WHEN** a request times out while other sources respond
- **THEN** the portal shows the available evidence, marks the affected source unavailable
  and offers a scoped retry without reporting a workload failure.

#### Scenario: A developer investigates from the service release

- **WHEN** a developer opens diagnostics from the Payments production release in a
  browser and follows the release link back
- **THEN** both views retain `team-payments / payments / osp-smoke-api / production`.
- **AND** a sensitive value in a source message is absent from the summary and links.

### Requirement: A developer can follow one current failure to its evidence

The portal SHALL lead with one supported failure for the selected release, the affected
resource, the evidence and a specific next check. It SHALL retain supporting observations
and provide paths to applicable events, logs and metrics with the supported filters.

#### Scenario: A pod cannot pull an image

- **WHEN** a current pod reports `ImagePullBackOff` alongside repeated warnings and
  a generic binding readiness failure
- **THEN** the developer sees the image pull failure once, the pod and release it
  affects, and a suggestion to check the published tag and package visibility.
- **AND** opening supporting evidence retains the service and environment and makes
  the time window or any required manual filters clear.

#### Scenario: A policy blocks the selected release

- **WHEN** a binding reports an admission denial for this release and an older pod
  also has warnings
- **THEN** the denial leads, with the constraint when available and a link to the
  relevant remediation guidance.

#### Scenario: The evidence does not identify a cause

- **WHEN** a binding is unready and the only warnings concern a previous revision
  or a separate dry run
- **THEN** the developer sees the unready binding and where to inspect it, with no
  diagnosis inferred from those warnings.

### Requirement: Production status explains which revision is running

For a production `rollout-service` the portal SHALL distinguish the bound release from
the observed Rollout, show the current step, pause reason, target and ready replicas
by revision where evidenced, and link back to the release when available. It MUST NOT
present a replica target as measured traffic or offer rollout mutations.

#### Scenario: A four-replica canary pauses

- **WHEN** `osp-smoke-api` has a parked Deployment and a Rollout paused for promotion
  at 25% with three stable and one candidate pod ready
- **THEN** the developer sees the pause, target and ready counts, and why the
  Deployment has zero replicas. Traffic share remains unknown without request evidence.

#### Scenario: No Rollout can be verified

- **WHEN** the production binding is visible but a unique matching Rollout is unavailable
- **THEN** the portal shows the binding and leaves rollout health unknown.

#### Scenario: A developer switches to development

- **WHEN** the same component has a development Deployment with one ready replica
- **THEN** the portal shows that Deployment's readiness without a missing canary warning.

### Requirement: Analysis and rollback show what has been verified

The portal SHALL distinguish the current candidate's analysis phase, metric outcomes
and measurement times from traffic evidence. It SHALL distinguish an abort, restoration
of stable replicas and correction of the bound release.

#### Scenario: An idle canary passes analysis

- **WHEN** `canary-scraped` passes and `success-rate` is 1
- **THEN** a measured zero request count for that canary and window is shown as no traffic.
- **AND** an absent request counter leaves traffic unknown. Neither case is described
  as successful requests.

#### Scenario: A failed measurement differs from a query error

- **WHEN** the current AnalysisRun reports a failed scrape, low success rate or a query error
- **THEN** the developer sees the reported outcome and affected metric with its available
  timestamp, distinct from a pending sample or unavailable analysis.

#### Scenario: Stable replicas return after an abort

- **WHEN** an abort is reported while a candidate pod remains
- **THEN** the portal reports the abort and leaves restoration unconfirmed.
- **AND** once all desired replicas are ready on the stable revision and the candidate
  has no remaining pods, it shows that recovery alongside any Degraded phase and
  unchanged binding.

### Requirement: Architecture links carry evidence

The portal SHALL let developers explore declared and observed relationships separately,
inspect their sources and follow a resource into scoped diagnostics. It MUST NOT infer a
call or dependency from a shared label, namespace or configured route alone.

#### Scenario: A developer follows an endpoint

- **WHEN** a Workload declares an endpoint and the observed HTTPRoute references a Service
- **THEN** the developer can inspect the declaration and the route's backend reference
  by keyboard and open the matching resource without losing the selection.

#### Scenario: Runtime evidence is partial or differs

- **WHEN** an observed target differs from the declared one or the runtime tree is unavailable
- **THEN** the declaration remains visible alongside the discrepancy or limitation,
  without inventing a connection or presenting missing observations as an outage.

### Requirement: Scoped service metrics

Diagnostics SHALL show the latest available CPU and memory readings with units
and sample times from the portal's authorised Observer for the selected environment.
The portal MUST keep service-wide readings separate from evidence for a revision.

#### Scenario: Inspect a service during a canary

- **WHEN** the caller can read metrics and Observer returns resource samples for
  the selected service in the last ten minutes
- **THEN** diagnostics shows recent samples with their times while candidate request
  volume remains unknown without independent revision-specific evidence

#### Scenario: Metrics unavailable

- **WHEN** permission is absent, the source fails or the window contains no samples
- **THEN** the portal identifies the limitation, preserves the other evidence and
  never substitutes zero or another environment's readings
