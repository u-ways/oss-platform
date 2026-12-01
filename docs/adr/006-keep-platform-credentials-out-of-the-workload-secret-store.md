# ADR 006: Keep platform credentials out of the workload secret store

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

OpenChoreo's k3d guide seeds the platform's own credentials (console passwords, OAuth client
secrets, the OpenSearch admin password) into OpenBao from a `postStart` script and syncs them back
out with ExternalSecrets, all with published values
([`values-openbao.yaml` at v1.3.3](https://github.com/openchoreo/openchoreo/blob/v1.3.3/install/k3d/common/values-openbao.yaml)).
OpenBao runs in dev mode, in memory, and its ClusterSecretStore `default` serves any
SecretReference in any project, so a developer could read a platform credential by naming its key
([External Secrets ClusterSecretStore](https://external-secrets.io/latest/api/clustersecretstore/)).
OpenBao 0.25.6's chart also renders the dev root token as a plain environment value of its
StatefulSet, readable by anyone who can read StatefulSets in its namespace, and the dev server
prints the token and its unseal key in a banner on every start, which ends up in the pod's log
and, through the logs module's Fluent Bit, in OpenSearch.

## Decision

Platform credentials are generated once per cluster into one Kubernetes Secret,
`oss-platform-system/openchoreo-credentials`, and every Secret a component reads is derived from
it by `scripts/openchoreo/credentials.py`. OpenBao holds workload secrets only: it seeds nothing,
its writer role is bound to one ServiceAccount, and its `postStart` revokes the root token once
OpenBao is configured. Its pod is excluded from log collection (`fluentbit.io/exclude: "true"`),
and a NetworkPolicy lets only External Secrets reach its API.

## Reasons for the decision

A Kubernetes Secret in a platform namespace is readable only by the platform's own RBAC, survives
an OpenBao restart, and needs no extra component. Deriving the consumer Secrets from one source
keeps a credential identical wherever it is used (the portal's client secret is in both ThunderID's
bootstrap and the portal). Revoking the root token makes its visible value useless seconds after
the dev server starts. A pod restart re-creates the same token until `postStart` revokes it again,
and a root token can create an orphan token that outlives that revocation; so the banner must not
reach the log store, and no pod other than External Secrets' controller may reach OpenBao in that
window.

| Alternative | Reason not chosen |
| --- | --- |
| Upstream's pattern: seed OpenBao, sync with ExternalSecrets | Any project's SecretReference could read the platform's credentials, and dev mode loses them on restart. |
| A second, namespace-restricted ClusterSecretStore with a deny policy | Three more objects and an OpenBao policy for no gain on one node. |
| The foundation's create-only `ensure_secret` per consumer Secret | One credential is needed in two Secrets, and the helper never adds a key to an existing Secret. |
| Moving the root token into `server.extraSecretEnvironmentVars` | The chart still renders the literal entry first, and server-side apply rejects the duplicate key. |

## Consequences

**Positive:**

- No platform credential is reachable through the workload secret store.
- One `just show-openchoreo-credentials` shows the logins; re-runs only add missing keys.

**Negative:**

- The revoked root token stays visible in the OpenBao StatefulSet, its Helm release Secret and
  `kubectl logs openbao-0`. The contract with `add-team-tenancy`: no identity outside the platform
  gets read access to namespace `openbao` (including `pods/log`), the right to exec into its pods,
  or the right to create ExternalSecrets that name the platform's paths.
- Fluent Bit caches pod metadata by name, so a cluster whose OpenBao first started without the
  log exclusion keeps shipping a replaced `openbao-0`'s banner until Fluent Bit restarts; it needs
  `just reset-opensearch` once. `just verify-openchoreo credentials` fails while OpenSearch holds
  a banner record.
- Workload secrets created through OpenChoreo live in OpenBao's memory and are lost when its pod
  restarts, until OpenBao moves to standalone mode with storage.

**Neutral:**

- A later layer that needs a platform credential adds a derived entry to
  `platform/openchoreo/credentials/credentials.json` instead of copying the value.

## Related documents

- OpenSpec change `add-openchoreo-core`, decisions D6 and D7.
- [`docs/platform-core.md`](../platform-core.md).
