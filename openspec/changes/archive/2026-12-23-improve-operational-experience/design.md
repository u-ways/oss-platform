# Design for investigating a service

## Context and boundaries

The [production record](../../../../releases/team-payments/osp-smoke-api/production.yaml)
declares four replicas for `team-payments / payments / osp-smoke-api / production`.
It cannot tell us how many are ready. Use this scope for examples and synthetic tests.
OpenChoreo 1.3.3 and Argo Rollouts 1.10.2 stay pinned in [versions.env](../../../../versions.env).
This change adds no dependency.

Own `platform/portal/operations/`, `tests/portal/operations/` and `docs/portal-operations.md`.
Export `OperationsView` from `index.tsx` using the shared module contract in the design
for `improve-portal-discoverability`.
The portal shell owns the build, navigation, registry, shared design and accessibility
patterns, and `just` integration. It supplies `{namespace, project, component, environment}`.
Use the shell's authorised reads and link builders. The service module supplies release
links when present. Keep the release identifier readable without a dead link when
that module is absent. Use test doubles for these interfaces before integration.

## Decisions

### Follow the caller's access

Resolve the selection against records the signed-in user can read. Match the binding's
owner and environment before using its resource tree. A component name alone can
select the wrong team. A [catalogue Group](../../../../docs/team-tenancy.md#portal-team-owners)
grants no access. Clear results when identity or scope changes and discard late replies.
Use bounded reads and record source, observation time and any source timestamp separately.

Start with the binding, tree and resource events used by
[`osp` diagnostics](../../../../cli/src/osp/apps.py). Confirm which fields and destinations
the signed-in portal actually supports. Keep a missing source visible as a limitation.
A cluster-wide proxy would bypass [caller permissions](../../../../docs/adr/014-register-apps-through-the-openchoreo-api-with-the-callers-own-login.md).
[Grafana requires a separate login](../../../../docs/observability.md#access) and the
[Rollouts dashboard](../../../../docs/progressive-delivery.md#dashboard) has broad visibility.
Neither is a data source for this module.

### Lead with one current blocker

Prefer an explicit rejection of the selected release, then a current failure on a
linked resource, then a failing binding condition. Break ties by latest evidence and
stable resource identity. Group repeats and keep supporting detail available. A list
sorted only by time can surface [dry-run denials](../../../../docs/policy-guardrails.md#reading-a-denial)
or warnings from a previous revision. If the cause is unclear, report the symptom.

Map known reasons to [troubleshooting guidance](../../../../docs/osp-cli.md#troubleshooting).
Show only safe status fields. Use existing scoped views for logs, events and metrics.
Pass a time window where supported. Explain any filters the developer must apply.
Do not copy raw events, log bodies, environment values or credentials into summaries,
links or recorded evidence.

### Separate rollout progress, analysis and recovery

Follow [ADR 011](../../../../docs/adr/011-ship-production-as-a-canary-through-workloadref.md).
Match the Rollout and its revisions to the binding, then use their observed status.
The Deployment alone would misreport production as suspended. Show target weight
beside ready replicas. Only an observed request series could establish traffic share.

Use the [current analysis](../../../../docs/progressive-delivery.md#analysis) when visible.
An idle canary and a missing request counter can both score 1. Require independent
request evidence for the same revision and window to report traffic. Show the
[abort and subsequent recovery](../../../../docs/progressive-delivery.md#promote-and-abort)
separately because the Rollout can remain Degraded after the stable replicas return.

### Explain each relationship

Start from the selected component. Show declared ownership, endpoints and dependencies
alongside authorised runtime references such as a Rollout's `workloadRef` or an
HTTPRoute backend. Let the developer inspect the source and follow a resource into
debugging. A single unlabelled graph would imply that configured routes prove calls.
Keep the relationships usable as a keyboard-navigable list even without a diagram.

## Verification and fallback

Exercise the module in isolation with synthetic responses, including absent sources
and delayed replies. Repeat the journeys in the integrated browser and record only
sanitised evidence, distinguishing fixtures from authorised observations. Use the
[existing portal tunnel](../../../../docs/platform-core.md#access) for any signed-in proof.
Do not trigger faults or change a release. If integration fails, the shell can withdraw
the operations entry while existing service and portal views remain available.

## Service measurements

Reuse the signed-in Observer client for a ten-minute resource window, checking the
native Metrics permission for that environment first. Project only timestamps and
numeric CPU and memory samples. An unrestricted Prometheus proxy would bypass
that decision. The service series cannot establish traffic for a particular revision.
