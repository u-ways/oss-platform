# ADR 005: Pull images from public registries and run no local registry

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The cluster needs images for its own components and for the applications it runs. Applications
are built in GitHub Actions and pushed to GHCR, which serves public images to anonymous clients
([GHCR documentation](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry)).
OpenChoreo's k3d guide adds an in-cluster registry for its workflow plane's builds and a k3d
mirror of `host.k3d.internal:10082` for it
([k3d config at v1.3.3](https://github.com/openchoreo/openchoreo/tree/v1.3.3/install/k3d/single-cluster)),
but this platform builds nothing in the cluster, and that mirror cannot work once every host
port binds loopback ([ADR 004](004-bind-platform-ports-to-loopback.md)). Anonymous pulls from
Docker Hub are rate limited
([Docker Hub usage](https://docs.docker.com/docker-hub/usage/)); on 2026-12-01 the server's
limit read `ratelimit-limit: 100;w=3600`, 100 pulls an hour.

## Decision

The foundation creates no image registry, registry mirror or pull-through cache, and the k3d
config has no `registries` key. Every workload pulls from its public upstream registry, and
application images are pulled anonymously from GHCR, without image pull secrets.

## Reasons for the decision

There is nothing to push to a local registry, and 100 anonymous Docker Hub pulls an hour cover
repeated rebuilds of a single-node cluster, whose platform images come mostly from GHCR, quay.io
and registry.k8s.io. A registry would be one more long-lived container with its own lifecycle,
storage and failure modes.

| Alternative | Reason not chosen |
| --- | --- |
| OpenChoreo's in-cluster registry with the `host.k3d.internal:10082` mirror | It serves in-cluster builds, which this platform does not do, and the mirror needs a non-loopback listener. |
| A k3d-managed registry | Nothing would push to it: CI pushes to GHCR. |
| A pull-through cache for Docker Hub | A long-lived container and its lifecycle for no measured need; kept as the fallback below. |

## Consequences

**Positive:**

- Nothing to run, back up or clean up for images; tearing the cluster down leaves only pulled
  images, which the teardown removes.
- The same image reference works in CI, on the server and in any other cluster.

**Negative:**

- Rebuilding the cluster pulls every image again, and Docker Hub's anonymous limit applies.
- A registry outage upstream stops new pulls.

**Neutral:**

- If pulls start failing with HTTP 429, the fallback is a pull-through cache
  (`k3d registry create oss-platform-cache --proxy-remote-url https://registry-1.docker.io`)
  with a `docker.io` mirror in the k3d config. Taking it contradicts the requirement "Images come
  from public registries", so it needs a new OpenSpec change that modifies that requirement, and
  an ADR that supersedes this one.

## Related documents

- The `add-platform-foundation` OpenSpec change (design D6)
- [ADR 004: Bind every platform port to loopback and reach UIs through same-port tunnels](004-bind-platform-ports-to-loopback.md)
- [k3d registries](https://k3d.io/stable/usage/registries/)
