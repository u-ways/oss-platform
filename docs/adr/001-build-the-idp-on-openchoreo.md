# ADR 001: Build the IDP on OpenChoreo

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

This project rebuilds a platform-engineering capstone as an open-source internal developer
platform. The course's reference stack is hand-built: kind, Keycloak, a bespoke teams API,
an operator and a UI. Its repository has no licence, so its code can be neither reused nor
maintained in public, and every portal, authentication and reconciliation piece would be
ours to write and keep alive.

## Decision

Build the platform on OpenChoreo v1.3.x (v1.3.3, released on 29 October 2026), installed on
a single-node k3d cluster with ThunderID as the identity provider. We use its control, data
and observability planes and its portal; applications are built by their own CI and reach
the cluster as images, so its CI (workflow) plane is not installed (`add-openchoreo-core`,
D4).

## Reasons for OpenChoreo

OpenChoreo already provides the parts the capstone asks for, under a licence that lets us
build in public:

- it is Apache-2.0 licensed and a CNCF Sandbox project
  ([repository](https://github.com/openchoreo/openchoreo),
  [CNCF project page](https://www.cncf.io/projects/openchoreo/));
- it organises a Backstage-powered portal, a control plane, a data plane, an observability
  plane and an optional CI plane around one Platform API
  ([README at v1.3.3](https://github.com/openchoreo/openchoreo/blob/v1.3.3/README.md));
- it ships a k3d single-cluster install whose values point at ThunderID
  ([install/k3d/single-cluster](https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d/single-cluster));
- its ComponentTypes render arbitrary CEL-templated resources: the `service` sample renders
  an HTTPRoute and an ExternalSecret beside its Deployment
  ([service.yaml](https://github.com/openchoreo/openchoreo/blob/v1.3.3/samples/getting-started/component-types/service.yaml)),
  so golden paths are configuration, not controllers we write.

| Alternative | Reason not chosen |
| --- | --- |
| The course's kind + Keycloak stack | Unlicensed code to rewrite, with every portal, authentication and reconciliation piece ours to maintain. |
| A Backstage-only portal on plain Kubernetes | A catalogue and templates, but no environments, promotion or runtime abstractions, so the control plane would still be bespoke. |

## Consequences

**Positive:**

- Environments, promotion, a portal, an API and identity come from one maintained project.
- Golden paths are ComponentTypes and Traits that the platform team owns as configuration.

**Negative:**

- A ComponentType's `workloadType` is one of `deployment`, `statefulset`, `cronjob`, `job`
  or `proxy`, and its primary resource's id must match it
  ([componenttype_types.go#L57-L65](https://github.com/openchoreo/openchoreo/blob/v1.3.3/api/v1alpha1/componenttype_types.go#L57-L65)).
  Production therefore either renders an Argo Rollout from a custom ClusterComponentType,
  to be proven by a spike in `add-progressive-delivery`, or renders a Deployment scaled to
  0 plus a Rollout with `workloadRef` (the fallback).
- Gatekeeper must be scoped so that OpenChoreo's own components pass the guardrails.
- The footprint is larger than a hand-built stack.
- The API is still `v1alpha1`, so upgrades may need migration work.

**Neutral:**

- Keycloak and kind from the course are dropped in favour of ThunderID and k3d.

## Related documents

- [OpenChoreo v1.3.3 release](https://github.com/openchoreo/openchoreo/releases/tag/v1.3.3)
- OpenSpec changes `add-platform-foundation`, `add-openchoreo-core` and
  `add-progressive-delivery` in `openspec/changes/`
- [Masterplan](../masterplan.drawio)
