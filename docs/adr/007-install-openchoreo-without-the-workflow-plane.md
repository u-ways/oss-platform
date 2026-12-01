# ADR 007: Install OpenChoreo without the workflow plane

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

OpenChoreo has four planes; the workflow plane builds images from source with Argo Workflows and
pushes them to an in-cluster registry that k3d nodes pull from through an insecure mirror on
`host.k3d.internal:10082`
([k3d guide at v1.3.3](https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d)). This
project's applications are built, scanned and published to GHCR by their own CI, gated by the
shared security workflow, and the server never holds GitHub credentials. The foundation publishes
every port on loopback and runs no registry or mirror ([ADR 005](005-pull-images-from-public-registries.md)).
The project's original decision was to run all four planes ([ADR 001](001-build-the-idp-on-openchoreo.md)).

## Decision

The platform installs OpenChoreo's control, data and observability planes only. Components are
deployed from prebuilt images through Workloads; the default ComponentTypes are applied without
their workflow references, and the portal's build features are turned off.

## Reasons for the decision

A second build path inside the cluster would bypass the CI security gate that every image must
pass, and would need the registry mirror that the foundation forbids. Without it the layer saves
about 1.5 to 2 GiB of memory, four ClusterWorkflows and their build pods.

| Alternative | Reason not chosen |
| --- | --- |
| Install the workflow plane for source-to-image demos | It duplicates the CI gate, needs a registry and an insecure node mirror, and costs memory. |
| Install it but leave it unused | Unused components still need upgrades, credentials and policy exemptions. |

## Consequences

**Positive:**

- Every image that runs on the platform passed the CI security gate.
- No registry, mirror or build pods on the server.

**Negative:**

- This deviates from the original four-plane decision; the project's plan settled it on
  2026-12-01, when this ADR was accepted.
- The portal shows no build or workflow views; builds are seen in the application's CI instead.

**Neutral:**

- The workflow plane can be added later as its own OpenSpec change.

## Related documents

- OpenSpec change `add-openchoreo-core`, decision D4.
- [`docs/platform-core.md`](../platform-core.md).
