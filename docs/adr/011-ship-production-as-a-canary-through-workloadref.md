# ADR 011: Ship production as a canary Rollout that references a parked Deployment

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-02 | u-ways | u-ways | none |

## Problem statement

The guardrails deny a running Deployment in production and admit an Argo Rollout with a canary
strategy ([`policies/require-rollout/`](../../policies/require-rollout/)), but OpenChoreo v1.3.3
renders every `deployment` component as a plain Deployment, and it has no Rollout workload type.
Its admission webhook requires exactly one resource whose kind is the workload type and accepts
other kinds, such as `argoproj.io/v1alpha1` `Rollout`, as extra resources
([`componenttype_types.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/api/v1alpha1/componenttype_types.go),
[`resource_template.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/validation/component/resource_template.go)).
A ReleaseBinding's readiness keys on that primary Deployment, and counts one with `replicas: 0`
as Suspended, which is Ready
([`controller_status.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/controller/releasebinding/controller_status.go)).
A trait may not remove a workload kind
([`trait_types.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/api/v1alpha1/trait_types.go)),
the config-hash and restart annotations land only on kind `Deployment`
([`pipeline.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/pipeline/component/pipeline.go),
[`renderedrelease/controller.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/controller/renderedrelease/controller.go)), and
plain environment variables live in one mutable ConfigMap per component and environment
([`derived.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/pipeline/component/context/derived.go)). Kinds without a built-in
health check, such as a Rollout, count as Healthy once they exist
([`renderedrelease/controller_status.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/controller/renderedrelease/controller_status.go)),
and every reconcile re-applies the rendered objects server-side with forced ownership, leaving
fields it does not render, such as a Rollout's `spec.paused` and status, to their own managers
([`renderedrelease/controller.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/controller/renderedrelease/controller.go)).
OpenChoreo's own per-component NetworkPolicy admits only same-namespace and system peers, so it
does not admit Prometheus
([`networkpolicy.go`](https://github.com/openchoreo/openchoreo/blob/v1.3.3/internal/networkpolicy/networkpolicy.go)). Argo Rollouts' `workloadRef` takes a Rollout's pod template from a Deployment
and, with `scaleDown: never`, leaves that Deployment's replicas alone
([migrating.md](https://github.com/argoproj/argo-rollouts/blob/v1.10.2/docs/migrating.md)).
Facts checked on 2026-12-01 against OpenChoreo v1.3.3 and Argo Rollouts v1.10.2 (design facts
F1-F8 and F13 of the OpenSpec change).

## Decision

Production workloads use our own ClusterComponentType `rollout-service`
([`platform/progressive-delivery/component-types/rollout-service.yaml`](../../platform/progressive-delivery/component-types/rollout-service.yaml)).
Outside production it renders a hardened Deployment. In `production`, decided by the environment
name, it renders the same Deployment at `replicas: 0` and a Rollout of the same name that
references it through `workloadRef`, with the steps 25% / pause until promoted / 50% / 30 s /
75% / 30 s and the platform's `success-rate` analysis. Plain environment variables are rendered
inline, so stable and canary pods never share configuration, and a production `workloadOverrides`
env change starts a canary like a new release does.

## Reasons for the decision

It is the only arrangement that passes the webhook, keeps the binding Ready, keeps OpenChoreo's
config-hash annotations reaching the pods (they land on the Deployment template the Rollout
copies), keeps one pod template, and matches the guardrail's documented escape hatch, so no
policy changes. Measured on the platform on 2026-12-01 (`docs/progressive-delivery.md`,
"Verified behaviour"): the webhook accepted the type, the binding was Ready, the Rollout Healthy
4/4, and OpenChoreo's re-apply never reset `pause: {}` or the canary's status.

| Alternative | Reason not chosen |
| --- | --- |
| Rollout with its own pod template, no Deployment in production | The binding stays at "Primary workload not found" for ever, and config changes no longer roll pods. |
| Rollout with its own template plus a parked Deployment | Two copies of the pod template that can drift apart; the hash annotation lands on the copy that runs nothing. |
| `workloadType: proxy` carrying a Rollout | Misuses proxy semantics (generic status, no workload view) for a real service. |
| A trait on the stock `service` type | That type has no security context (root prevention denies it) and shares the env ConfigMap; a trait can be forgotten and cannot remove the Deployment. |
| A Rollout applied beside OpenChoreo (an overlay) | Two sources of truth for one workload; kept only as the fallback had the webhook refused the type. |

## Consequences

**Positive:**

- One type that a team picks once: rolling Deployments before production, a policy-compliant
  canary in production that rolls back on its own.
- Production releases stay OpenChoreo releases, recorded in git as ReleaseBindings under
  `releases/`.

**Negative:**

- OpenChoreo's portal and `occ` show production as suspended, because the primary workload is the
  parked Deployment; `just get-rollout` and the Rollouts dashboard are the production views.
- The data-plane agent needs a ClusterRole for `argoproj.io` Rollouts beside its chart's role.
- The type renders its own `prometheus-scrape` NetworkPolicy, because OpenChoreo's per-component
  policy does not admit Prometheus.
- Mounted config files still share one ConfigMap between stable and canary pods.

**Neutral:**

- The type is ours to maintain; its Service, routes and secret resources follow the upstream
  sample `service` type (Apache-2.0, credited in [`NOTICE`](../../NOTICE)).

## Related documents

- OpenSpec change `add-progressive-delivery` (design D1-D3, D10, D11).
- [`docs/progressive-delivery.md`](../progressive-delivery.md), the operator guide.
- [ADR 008](008-scope-guardrails-by-environment-label.md), which scopes the guardrails to
  production and staging.
