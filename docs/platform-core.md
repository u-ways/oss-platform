# Platform core

The platform core is [OpenChoreo](https://openchoreo.dev) v1.3.3 on the foundation's k3d cluster:
its control plane (API, controllers, cluster gateway and the Backstage-based portal), its data
plane, and its observability plane with OpenSearch logs and traces, plus ThunderID as the identity
provider and OpenBao behind External Secrets for workload secrets. It is installed as reviewed,
pinned code: every chart archive is checked against `versions.env`, every values file and
manifest lives in [`platform/openchoreo/`](../platform/openchoreo/), and no published default
credential survives. The OpenSpec change is `add-openchoreo-core`.

OpenChoreo's workflow plane is not installed: applications are built, scanned and published by
their own CI and arrive as images ([ADR 007](adr/007-install-openchoreo-without-the-workflow-plane.md)).
Platform credentials are generated into one Kubernetes Secret and never stored in OpenBao
([ADR 006](adr/006-keep-platform-credentials-out-of-the-workload-secret-store.md)).

```text
Workstation: browser, occ, MCP clients
   │  just open-portal  →  ssh -L 8180, 11080, 19080 (same port both ends, 127.0.0.1 only)
   ▼
Server 127.0.0.1:{8180,11080,19080} → k3d load balancer → node → kgateway proxies
   :8180  Gateway gateway-default / openchoreo-control-plane
            openchoreo.localhost         → Backstage portal
            api.openchoreo.localhost     → openchoreo-api (REST, /health, /mcp)
            thunder.openchoreo.localhost → ThunderID (OIDC, /console)
   :11080 Gateway gateway-default / openchoreo-observability-plane
            observer.openchoreo.localhost → observer (REST, /health, /mcp)
   :19080 Gateway gateway-default / openchoreo-data-plane
            <env>-<ns>.openchoreoapis.localhost/<component>-<endpoint> → workloads in dp-*
Pods → *.openchoreo.localhost → CoreDNS hairpin (foundation) → node IP → same ports

controller-manager ── cluster-gateway (WebSocket, mTLS) ── cluster-agent (data plane)
                                                       └── cluster-agent (observability plane)
ClusterSecretStore "default" → OpenBao (dev mode, root token revoked, reachable from External
  Secrets only, its log never collected): workload secrets only
Secret oss-platform-system/openchoreo-credentials → derived Secrets in thunder,
  openchoreo-control-plane and openchoreo-observability-plane
```

## Bring-up and install

```bash
just create-platform                      # create or start the cluster, then install every layer
just install-openchoreo                   # converge OpenChoreo: every phase, in order
just install-openchoreo data-plane        # one phase on an installed cluster
just verify-openchoreo                    # one PASS or FAIL line per check
just verify-openchoreo smoke footprint    # only the named checks
```

`just create-platform` is the platform's only bring-up recipe: later layers append their install
step to `scripts/openchoreo/create-platform.sh`. A fresh install takes about 15 minutes, most of
it pulling images; a second `just install-openchoreo` takes about 30 seconds and restarts nothing
(only the OpenSearch modules' setup Jobs run again). `just reset-identity` and
`just reset-opensearch` start ThunderID or OpenSearch over (see "Runbooks").

The install runs seven phases, each waiting until its objects are ready:

| Phase | What it does |
| --- | --- |
| `credentials` | Generates missing keys of Secret `oss-platform-system/openchoreo-credentials` and applies the Secrets derived from it |
| `prerequisites` | Gateway API CRDs (sha256-checked), cert-manager, External Secrets, kgateway, OpenBao behind its NetworkPolicy, and ClusterSecretStore `default` |
| `identity` | ThunderID, bootstrapped from `platform/openchoreo/identity/values-thunder.yaml` |
| `control-plane` | Control-plane CRDs and release, portal organisation file, cluster-gateway CA copy, automation client's role binding and `default` namespace label |
| `defaults` | Environments, the deployment pipeline, Projects `default` and `smoke`, and OpenChoreo's ComponentTypes and Traits |
| `data-plane` | Data-plane release, ClusterDataPlane `default`, and every ProjectReleaseBinding Ready |
| `observability-plane` | Observability-plane release, the OpenSearch logs and tracing modules, the events collector, ClusterObservabilityPlane `default` |

| Namespace | What lives there |
| --- | --- |
| `oss-platform-system` | Secret `openchoreo-credentials`, the source of every generated credential |
| `cert-manager`, `external-secrets` | cert-manager and External Secrets Operator |
| `openbao` | OpenBao in dev mode, ServiceAccount `external-secrets-openbao` |
| `thunder` | ThunderID and its bootstrap Secret |
| `openchoreo-control-plane` | kgateway, the API, controllers, cluster gateway, portal and their gateway |
| `openchoreo-data-plane` | The data plane's cluster agent and gateway |
| `openchoreo-observability-plane` | Observer, OpenSearch, Fluent Bit, collectors, adapters and their gateway |
| `default` | OpenChoreo resources (labelled `openchoreo.dev/control-plane=true`), no pods |
| `dp-default-<project>-<env>-<hash>` | Created by OpenChoreo for each Project and environment |

The portal reads `/app/catalog-entities/org.yaml` from the read-only directory mount of
ConfigMap `openchoreo-control-plane/portal-team-groups`. The control plane seeds the default
`openchoreo-users` Group and preserves the [team owners](team-tenancy.md#portal-team-owners)
on reinstall. The stock catalogue locations and templates stay in place.

The layer uses about 2.2 GiB of memory; `just verify-openchoreo footprint` fails above 6 GiB.
OpenSearch alone takes about 1.3 GiB.

## Access

Every OpenChoreo gateway URL uses the foundation's ports on the workstation, on the server and inside pods
alike, so OAuth redirects, issuers and MCP resource identifiers never differ between machines
([the same-port rule](access.md#the-same-port-everywhere)). Run the optional access check
with ports 8180 and 11080 free. Then keep the portal tunnel open in its own terminal.
If `just open-tunnels` is already forwarding the gateways, use that session.

```bash
just verify-portal-access # opens its own tunnel, checks the portal, sign-in redirect and observer
just open-portal          # forwards 8180, 11080 and 19080 until Ctrl+C
```

| What | URL |
| --- | --- |
| Portal | `http://openchoreo.localhost:8180` |
| API, its health, control-plane MCP | `http://api.openchoreo.localhost:8180`, `.../health` (no token), `.../mcp` |
| ThunderID, its console | `http://thunder.openchoreo.localhost:8180`, `.../console` |
| Observer, observability MCP | `http://observer.openchoreo.localhost:11080`, `.../mcp` |
| Applications | `http://<env>-<cp-namespace>.openchoreoapis.localhost:19080/<component>-<endpoint>/` |

`*.localhost` resolves to loopback on both machines without any hosts-file entry. Inside the
cluster the foundation's CoreDNS hairpin sends those names to the k3d node, so pods use the same
URLs. Server-to-server calls that OpenChoreo already sends to in-cluster Services keep doing so
(the observer's JWKS and token calls to `thunder-service.thunder.svc.cluster.local:8090`, the
charts' internal API URLs on 8080); no browser or client ever sees them.

Three callbacks stay on the workstation itself and need no tunnel: `occ login` listens on
`http://127.0.0.1:55152/auth-callback`, and interactive MCP clients on
`http://localhost:8075/callback` or `http://127.0.0.1:19876/mcp/oauth/callback`.

For [team requests](team-tenancy.md#team-journey), start `just serve-teams` on the workstation.
In the signed-in portal open **Create → Import to Catalog → Support → Teams**. Leave the import
form blank. The [Support button](https://github.com/openchoreo/backstage-plugins/blob/v1.3.3/packages/portal-app/src/components/catalog/CustomCatalogImportPage.tsx#L80)
opens a menu with a link to `http://127.0.0.1:8765/` in a new tab. This view runs locally,
needs no tunnel of its own and requires a one-time pairing code. **Back to OpenChoreo** returns
to the portal. If you lack catalogue import permission, use **Support → Teams** on the
[catalogue graph](http://openchoreo.localhost:8180/catalog-graph).

The gateways speak plain HTTP; nothing leaves either machine unencrypted except through ssh.

## Logins

```bash
just show-openchoreo-credentials        # console URL, admin@openchoreo.dev and the ThunderID admin
just show-openchoreo-credentials --all  # every console user
```

| Who | Where | User |
| --- | --- | --- |
| Platform admin | Portal | `admin@openchoreo.dev` (group `admins`) |
| Developer | Portal | `developer@openchoreo.dev` (group `developers`) |
| Platform engineer | Portal | `platform-engineer@openchoreo.dev` (group `platform-engineers`) |
| SRE | Portal | `sre@openchoreo.dev` (group `sres`) |
| ThunderID administrator | `http://thunder.openchoreo.localhost:8180/console` | `admin` |

Every password, client secret and token is generated once per cluster (32 characters with
upper- and lower-case letters, digits and `-` or `_`) into Secret
`oss-platform-system/openchoreo-credentials`. The Secrets that components read are derived from
it, as [`credentials.json`](../platform/openchoreo/credentials/credentials.json) maps them, so
one credential has the same value everywhere. Re-runs only add missing keys. The published
defaults of OpenChoreo's quick start and of the OpenSearch image are listed once, in
[`published-defaults.txt`](../platform/openchoreo/published-defaults.txt): `just check` fails if
one appears anywhere else, and `just verify-openchoreo credentials` proves each is rejected.
Self-registration is off.

ThunderID holds OAuth applications only for the portal, `occ` (`openchoreo-cli`), interactive
MCP clients (`user_mcp_client`), the service MCP client (`service_mcp_client`), the observer, the
ThunderID system application (`openchoreo-system-app`) and `oss-platform-automation`, a
client-credentials client bound to the `admin` role that server-side recipes use.

## occ

On the workstation, with `just open-portal` running in another terminal:

```bash
just login-occ                          # installs the pinned occ, points it at the API, signs in
occ project list --namespace default    # default and smoke
```

`just login-occ` installs occ `OPENCHOREO_VERSION` through the repository's tool installer (the
same pin the server uses), fails with a hint when the API's `/health` does not answer through
the tunnel, runs `occ config controlplane update default --url http://api.openchoreo.localhost:8180`
and starts the PKCE sign-in in the browser.

On the server, recipes sign in as `oss-platform-automation` in a temporary home directory, with
the client ID and secret in `OCC_CLIENT_ID` and `OCC_CLIENT_SECRET` (environment, never
arguments), and remove the directory afterwards:

```bash
occ config controlplane update default --url http://api.openchoreo.localhost:8180
occ login --client-credentials
```

## MCP

Both MCP servers are protected by ThunderID tokens and answer JSON-RPC over HTTP; answers come as
an event stream (`data:` lines), and neither sends a session header.

| Server | URL |
| --- | --- |
| Control plane | `http://api.openchoreo.localhost:8180/mcp` |
| Observability plane | `http://observer.openchoreo.localhost:11080/mcp` |

**Interactive clients** sign in with the public PKCE client `user_mcp_client` through the
servers' OAuth protected-resource metadata. A generic HTTP MCP client configuration:

```json
{
  "mcpServers": {
    "openchoreo": { "type": "http", "url": "http://api.openchoreo.localhost:8180/mcp" },
    "openchoreo-observability": { "type": "http", "url": "http://observer.openchoreo.localhost:11080/mcp" }
  }
}
```

**Header-token clients.** Some MCP clients refuse to send credentials to a plain-HTTP token
endpoint that is not literally `localhost`. For those, print a token and pass it as a header:

```bash
just show-mcp-token     # prints one access token, valid for one hour, for both servers
```

```json
{
  "mcpServers": {
    "openchoreo": {
      "type": "http",
      "url": "http://api.openchoreo.localhost:8180/mcp",
      "headers": { "Authorization": "Bearer <token from just show-mcp-token>" }
    }
  }
}
```

The header token belongs to `service_mcp_client`, which the control-plane chart binds to the
`admin` role: **it is an admin token**, valid for one hour. Treat it like a password and let it
expire.

## Namespace and label contract

[`platform/openchoreo/namespaces.yaml`](../platform/openchoreo/namespaces.yaml) records what later
layers select on:

- `systemNamespaces`: this layer's namespaces; none carries `openchoreo.dev/environment`.
- `excludedPods`: the metrics module's pods in `openchoreo-observability-plane`, which
  `add-observability` owns and budgets (by name, because operator-created pods carry no Helm
  label).
- `environmentNamespaces`: a ProjectReleaseBinding renders its project's namespace
  `dp-<cp-namespace>-<project>-<environment>-<hash8>` (63 characters at most), labelled
  `openchoreo.dev/environment`, `openchoreo.dev/project` and `openchoreo.dev/namespace`. Rendered
  Deployments and pods carry the same labels plus `openchoreo.dev/component`. Guardrails select
  production with `openchoreo.dev/environment=production`.
- `verificationNamespaces`: throwaway namespaces of a running verification, labelled
  `oss-platform.dev/verify`, may carry the environment label.

Only namespaces that match the `dp-*` pattern, and verification namespaces, may carry
`openchoreo.dev/environment`. `stray_environment_namespaces` in `scripts/lib/kube.sh` lists any
other; `just verify-openchoreo namespaces` fails naming them, and the guardrails layer reuses the
same helper.

**The ProjectReleaseBinding rule.** Nothing but a ProjectReleaseBinding creates a project's
namespace in an environment, so every Project needs one binding per environment it deploys to.
Project `default` has bindings for development, staging and production; Project `smoke` only for
development.

## Verification

`just verify-openchoreo` runs these checks, each printing PASS or FAIL, and exits non-zero when
any fails (rows for the aggregate verify through `VERIFY_ROWS`, as every layer does):

| Check | What it proves |
| --- | --- |
| `releases` | Every Helm release is deployed at its pinned chart version |
| `pods` | Every workload in the system namespaces is ready, and no container is crash-looping or failing to pull |
| `planes` | Both cluster agents are connected, the data plane references the observability plane, the observer answers |
| `defaults` | The environments and promotion order, Projects, ComponentTypes and Traits, no workflow plane, every ProjectReleaseBinding Ready |
| `credentials` | Every derived Secret equals its source, no value is a published default, OpenSearch and OpenBao reject the published credentials (OpenBao's own refusal only), and no stored log holds OpenBao's start banner |
| `secrets` | The writer role accepts only its ServiceAccount, a value written to OpenBao arrives through an ExternalSecret, and the check's namespace and OpenBao path are removed again |
| `identity` | The issuer, the OAuth applications, self-registration off, and a sign-in with the generated password (the published one fails) |
| `portal`, `api` | The portal answers; the API's `/health` needs no token, everything else does, and the automation token works |
| `occ` | occ signs in with client credentials and lists the Projects |
| `mcp` | Both MCP servers refuse a request without a token and list their tools with one; the token lives at most one hour |
| `namespaces` | The namespace contract holds on the live cluster |
| `smoke` | podinfo deploys through `occ apply` to development, answers through the data-plane gateway with its pinned version, shows up in the observer's logs and in the audit trail from this run, and is removed again |
| `footprint` | The layer's pods use at most 6 GiB (prints the total and the five largest) |

`just check-openchoreo`, part of `just check`, renders every release with the pinned charts and
checks the output offline: no floating image, the same-URL rule (also on our values files and
manifests), no published default, the security-relevant values of the charts that have no values
schema, and the vendored files and their attribution.

## Runbooks

**Reset identity from scratch.** The ThunderID bootstrap runs only on its first install, and a
successful setup Job deletes itself. To start identity over (for example after deleting a user):

```bash
just reset-identity      # uninstall thunder, delete its claims, run the identity and control-plane phases
```

The users keep their passwords, which come from the source Secret. To generate new ones, remove
the user keys from the source Secret first, then reset (the credentials tool adds missing keys
only):

```bash
just run-kubectl -n oss-platform-system patch secret openchoreo-credentials --type=json \
  -p '[{"op": "remove", "path": "/data/user-admin-password"}]'
just install-openchoreo credentials
just reset-identity
```

**A failed first identity install.** `helm upgrade` never re-runs ThunderID's `pre-install`
bootstrap, so a first install that failed half-way cannot be repaired by re-running it. Run
`just reset-identity`.

**Rotate a console password.** Change it in the ThunderID console as `admin`. The source Secret
then no longer matches; `just show-openchoreo-credentials` keeps showing the old value.

**Workload secrets after an OpenBao restart.** OpenBao runs in dev mode, in memory: secrets
created through OpenChoreo's secret management are lost when pod `openbao-0` restarts, and must
be created again. Platform credentials are unaffected (they live in Kubernetes Secrets). The
install replaces `openbao-0` only when its pod template really changed.

**The OpenSearch admin password.** OpenSearch reads its users from Secret
`openchoreo-observability-plane/opensearch-internal-users` on its first start only. It holds just
`admin`, with a bcrypt hash of the generated password; the image's demo users are never created.
To start OpenSearch over, run `just reset-opensearch`: it uninstalls the logs module, deletes its
claim and that Secret, and runs the `observability-plane` phase again. Every stored log, trace,
event and audit record is lost.

**OpenBao's start banner in the logs.** The OpenBao dev server prints its root token on every
start. Its pod is excluded from log collection and only External Secrets can reach its API, but
Fluent Bit caches pod metadata by pod name: on a cluster whose `openbao-0` first started without
that exclusion, `just verify-openchoreo credentials` fails, naming banner records in OpenSearch.
Run `just reset-opensearch` once; it removes them and restarts Fluent Bit with fresh metadata.

**Rebuild.** `just delete-cluster`, then `just create-platform`. Credentials are regenerated.

## Troubleshooting

- **`just verify-openchoreo planes` fails with a plane not connected.** Check the plane's
  `cluster-agent-*` pod and its log, then `just install-openchoreo data-plane` (or
  `observability-plane`), which re-registers the plane with the agent's current CA.
- **A sign-in loops back to the portal.** Open the portal through `just open-portal` (port 8180 on
  the workstation), not through another port; the redirect URI is exact.
- **Pods cannot reach `*.openchoreo.localhost`.** The hairpin needs `NodeHosts`; run
  `just create-cluster` ([foundation guide](platform-foundation.md#reboot)).
- **`kubectl top` shows nothing.** metrics-server is part of k3s; `just verify-foundation addons`
  checks it.
