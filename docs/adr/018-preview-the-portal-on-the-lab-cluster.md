# ADR 018: Preview the portal on the lab cluster

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-23 | u-ways | u-ways | none |

## Problem statement

Tests with synthetic data can exercise the compiled frontend. Checking the live
identity, catalogue, permissions and Observer also needs the installed backend.
Publishing an image to a public registry for each preview would expose an
unreviewed build. A control-plane install reconciles unrelated resources.

## Decision

Keep the public image default of [ADR 005](005-pull-images-from-public-registries.md).
For an explicitly requested lab preview only, transfer the tested portal image
using [Docker image save](https://docs.docker.com/reference/cli/docker/image/save/)
through the same delegated connection used for server recipes. Check the build
receipt and image identity on the workstation, server and single cluster node.
No registry, mirror or pull secret is needed.

Change just the Backstage container image under the server lock. Require the
existing [IfNotPresent policy](https://kubernetes.io/docs/concepts/containers/images/#image-pull-policy).
Use a [conditional update](https://kubernetes.io/docs/reference/using-api/api-concepts/#updates-to-existing-resources)
so a competing change stops the preview. Check rollout and portal readiness.
Restore the previous image after a failed switch only while the preview still owns
that revision. Never change team membership, releases or permissions to run the test.

## Reasons for the decision

The same portal address, sign-in and underlying resources support a direct comparison.
The public chart and its values remain suitable for a clean install.

| Alternative | Reason not chosen |
| --- | --- |
| Publish every preview | Requires external publication before acceptance. |
| Replace the control-plane release | Reconciles unrelated resources during a frontend check. |
| Run a separate portal | Changes the origin and sign-in path under test. |

## Consequences

- A preview can briefly interrupt portal access and remains until restored or reconciled.
- The preview relies on the image on this lab node. Restore stock before rebuilding it.
- Permanent distribution still requires a reviewed public image and an immutable pin.

## Related documents

- [Portal guide and rollback](../portal.md#package-and-roll-back)
- [Portal discovery proposal](../../openspec/changes/archive/2026-12-23-improve-portal-discoverability/proposal.md)
