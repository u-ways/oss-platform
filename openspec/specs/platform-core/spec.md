# platform-core Specification

## Purpose

Provides the OpenChoreo installation that every developer-facing layer builds on: pinned planes and
prerequisites, generated credentials, the workload secret store, the identity bootstrap, default
platform resources, access to the portal, API, observer and applications from the workstation and
from pods, `occ` and MCP access, the namespace and label contract that policies select on, the
platform bring-up recipe, and the layer's health verification.

## Requirements

### Requirement: Pinned OpenChoreo release and dependencies

The platform SHALL install OpenChoreo 1.3.3 (control, data and observability plane charts), Gateway
API v1.5.1, cert-manager v1.19.4, External Secrets Operator 2.0.1, kgateway v2.3.11, the OpenBao
chart 0.25.6, the ThunderID chart 1.0.1, and the OpenSearch logs 0.7.0, OpenSearch tracing 0.8.0
and events collector 0.1.2 modules. Every one of these versions and every chart archive checksum
MUST come from `versions.env`, and helm MUST be the pinned helm that `versions.env` already defines.

#### Scenario: Pins are complete

- **WHEN** `just check` runs and one of these versions, a chart archive checksum, or the Gateway API
  manifest's sha256 is missing from `versions.env` or malformed
- **THEN** it fails and names the missing or malformed variable

#### Scenario: Chart archive checksum mismatch

- **WHEN** a downloaded chart archive does not match its pinned sha256
- **THEN** the install or render exits non-zero, names the chart with the expected and actual
  checksums, and makes no cluster call with it

#### Scenario: Installed releases match the pins

- **WHEN** `just verify-openchoreo releases` runs on an installed cluster
- **THEN** every Helm release of this layer reports the chart version pinned in `versions.env`, and
  the check prints PASS

### Requirement: No floating images

Every container image that the rendered releases of this layer run, including init containers,
MUST carry an explicit tag or digest, and that tag MUST NOT be `latest` or `latest-dev`.

#### Scenario: Rendered images are pinned

- **WHEN** `just check-openchoreo` renders every release of this layer with the repository's values
- **THEN** it fails and names the image if any image reference has no tag, or a tag of `latest` or
  `latest-dev`

### Requirement: Install from reviewed files only

The install SHALL read values files and manifests only from the repository. It MUST NOT execute a
downloaded script, read a values file or manifest from a URL, or apply the Gateway API manifest
before checking its sha256 against `versions.env`. Development tools that refresh vendored files
SHALL fetch from a git tag, not from raw file URLs.

#### Scenario: Gateway API checksum mismatch

- **WHEN** the downloaded Gateway API manifest does not match its pinned sha256
- **THEN** the install exits non-zero, names the file with the expected and actual checksums, and
  applies nothing from it

#### Scenario: No remote scripts or values

- **WHEN** `just check` scans `platform/openchoreo/`, `scripts/openchoreo/` and this layer's entry
  scripts in `scripts/`
- **THEN** it fails on any reference to `raw.githubusercontent.com`, any download piped into a shell,
  and any `--values` or `-f` argument that is a URL

### Requirement: Vendored upstream resources stay identical and attributed

The OpenChoreo default resources copied into the repository SHALL be byte-identical to their files
at the upstream tag v1.3.3, and each MUST be listed with its sha256 and source path. Every vendored
or derived upstream file MUST be named in `NOTICE`, and the Apache-2.0 licence text MUST be in
`LICENSES/Apache-2.0.txt`.

#### Scenario: A vendored file was edited

- **WHEN** a vendored file's sha256 differs from the recorded value, or a vendored file is not listed
- **THEN** `just check` fails and names the file

#### Scenario: Attribution missing

- **WHEN** a path listed in `SHA256SUMS`, or a file whose header says it is modified or taken
  unchanged from upstream, or that it holds upstream's content, is not named in `NOTICE`, or
  `LICENSES/Apache-2.0.txt` is missing
- **THEN** `just check` fails and names the path

### Requirement: Ordered and idempotent installation

`just install-openchoreo` SHALL run the phases `credentials`, `prerequisites`, `identity`,
`control-plane`, `defaults`, `data-plane` and `observability-plane` in that order, each waiting
until its objects are ready. A re-run SHALL converge without restarting pods, changing generated
credentials or replacing the control-plane CA that the install copied.

#### Scenario: Fresh install

- **GIVEN** a cluster created by the foundation with no OpenChoreo objects
- **WHEN** `just install-openchoreo` runs
- **THEN** it exits 0 and `just verify-openchoreo` then reports PASS for every check

#### Scenario: Second run changes nothing

- **GIVEN** `just install-openchoreo` has succeeded
- **WHEN** it runs again
- **THEN** it exits 0, no long-running pod (of a Deployment, StatefulSet or DaemonSet) in the
  `systemNamespaces` of `platform/openchoreo/namespaces.yaml` has restarted or been replaced, only
  the OpenSearch modules' setup Jobs have run again, and the `resourceVersion` of Secret
  `openchoreo-credentials` and of every Secret derived from it is unchanged

#### Scenario: Control-plane CA survives a re-run

- **GIVEN** `just install-openchoreo` has succeeded
- **WHEN** it runs again
- **THEN** ConfigMap `cluster-gateway-ca` in `openchoreo-control-plane` still holds a PEM certificate
  equal to the `ca.crt` of Certificate `cluster-gateway-ca`

#### Scenario: OpenBao restarts only for a template change

- **GIVEN** the OpenBao pod's `controller-revision-hash` equals the StatefulSet's
  `status.updateRevision`
- **WHEN** the `prerequisites` phase runs
- **THEN** pod `openbao-0` is not deleted, whatever the StatefulSet's `status.currentRevision` says

#### Scenario: A phase fails

- **WHEN** a phase's readiness wait times out
- **THEN** the install exits non-zero naming the phase and the object it waited for, and no later
  phase runs

#### Scenario: An interrupted hash pod does not block the next run

- **GIVEN** a pod `opensearch-hash` left in `openchoreo-observability-plane` by an interrupted
  install, and no Secret `opensearch-internal-users`
- **WHEN** the `observability-plane` phase runs
- **THEN** it deletes that pod before starting its own, removes its own when it ends, and names
  kubectl's error if the hash cannot be computed

#### Scenario: No plane without its agent's CA

- **WHEN** the agent CA in Secret `cluster-agent-tls` is missing or is not a PEM certificate
- **THEN** the phase fails without applying ClusterDataPlane or ClusterObservabilityPlane `default`

#### Scenario: One phase on request

- **WHEN** `just install-openchoreo data-plane` runs on an installed cluster
- **THEN** only the `data-plane` phase runs

### Requirement: Platform bring-up recipe

`just create-platform` SHALL bring the platform up on the server: it SHALL create or start the
cluster through the foundation's `create-cluster` and then run `install-openchoreo`. It SHALL be a
delegated `server` recipe, and later layers SHALL extend it by appending their install steps rather
than adding another bring-up recipe.

#### Scenario: Bring-up from nothing

- **GIVEN** a server with the pinned tools and no `oss-platform` cluster
- **WHEN** `just create-platform` runs from the workstation
- **THEN** the cluster is created, OpenChoreo is installed, the recipe exits 0, and a following
  `just verify-openchoreo` prints PASS for every check

#### Scenario: Delegation shape

- **WHEN** `just check-lint` inspects the justfile
- **THEN** `create-platform`, `install-openchoreo`, `verify-openchoreo`,
  `show-openchoreo-credentials`, `show-mcp-token`, `reset-identity` and `reset-opensearch` each
  have `[positional-arguments]`, the body `@scripts/on-server.sh {{ recipe_name() }} "$@"` and an
  executable `scripts/openchoreo/<recipe>.sh`

### Requirement: Recovery recipes

The identity and OpenSearch runbooks SHALL be recipes, so that no runbook changes the cluster by
hand. `just reset-identity` SHALL uninstall release `thunder`, delete its claims and run the
`identity` and `control-plane` phases again; `just reset-opensearch` SHALL uninstall the logs
module, delete its claim and Secret `opensearch-internal-users` and run the `observability-plane`
phase again. Both SHALL hold the install lock, act only on the platform cluster, and stop at the
first failed step.

#### Scenario: Identity starts over

- **WHEN** `just reset-identity` runs on an installed cluster
- **THEN** release `thunder` and the claims labelled `app.kubernetes.io/instance=thunder` are
  deleted before `install-openchoreo identity control-plane` runs, and the users sign in with the
  passwords in `openchoreo-credentials`

#### Scenario: OpenSearch starts over

- **WHEN** `just reset-opensearch` runs on an installed cluster
- **THEN** release `observability-logs-opensearch`, its claim and Secret
  `opensearch-internal-users` are deleted before `install-openchoreo observability-plane` runs

#### Scenario: A failed step stops the reset

- **WHEN** the uninstall or the claim deletion fails, the cluster is not the platform's, or another
  install holds the lock
- **THEN** the recipe exits non-zero and runs no later step

### Requirement: Generated platform credentials

The platform SHALL generate, once per cluster, every password, client secret and token this layer
needs, including the ThunderID console admin password, into Secret `openchoreo-credentials` in
namespace `oss-platform-system`. Each value MUST meet the foundation's strength rule. A re-run SHALL
add missing keys and MUST NOT change existing ones. Secrets SHALL be written with base64 `data`
only, never `stringData`.

#### Scenario: First run

- **GIVEN** the Secret does not exist
- **WHEN** the `credentials` phase runs
- **THEN** the namespace and the Secret exist with every key, and each value has at least 32
  characters with upper-case letters, lower-case letters, digits and `-` or `_`

#### Scenario: A key is added later

- **GIVEN** the Secret exists without a key that the current version needs
- **WHEN** the `credentials` phase runs
- **THEN** that key is added and every other value is unchanged

#### Scenario: Unchanged re-apply is a no-op

- **WHEN** the credentials tool runs twice against a stubbed kubectl
- **THEN** both runs send manifests with `data` and no `stringData`, and the second run sends the
  same bytes as the first

### Requirement: Consumer Secrets derive from one source

Every Secret that a platform component reads for these credentials SHALL be derived from
`openchoreo-credentials`, so one credential has the same value wherever it is used. ThunderID's
console admin password SHALL be read from a derived Secret through `setup.admin.passwordRef`, so the
chart neither generates nor stores its own.

#### Scenario: Derived values match

- **WHEN** `just verify-openchoreo credentials` runs
- **THEN** each value in `thunder-bootstrap-secrets` (namespace `thunder`), `backstage-secrets`
  (`openchoreo-control-plane`), `opensearch-admin-credentials` and `observer-secret`
  (`openchoreo-observability-plane`) equals its source key, Secret `thunder/thunder-admin-credentials`
  does not exist, and the check prints PASS

### Requirement: Published defaults are replaced

No password, client secret or token used by this layer SHALL equal a value that OpenChoreo's quick
start or the images it installs publish. Those values SHALL be listed once, in
`platform/openchoreo/published-defaults.txt`, and no listed value MUST appear anywhere else in the
repository's OpenChoreo files, its docs or the rendered manifests.

#### Scenario: Published values absent from code

- **WHEN** `just check` scans `platform/openchoreo/`, `scripts/openchoreo/`, this layer's entry
  scripts, `docs/` and the rendered releases
- **THEN** it fails and names the file if it finds any value listed in
  `platform/openchoreo/published-defaults.txt` outside that file, or an OpenBao dev root token set
  to `root`

#### Scenario: Published values rejected live

- **WHEN** `just verify-openchoreo credentials` runs
- **THEN** OpenSearch answers 401 to user `admin` with `ThisIsTheOpenSearchPassword1` and to every
  OpenSearch demo user listed in `published-defaults.txt` with its listed password, 200 to `admin`
  with the generated password, and OpenBao rejects both the token `root` and the generated root token
- **AND** the check fails, rather than passes, when `bao status` does not succeed in `openbao-0` or
  OpenBao gives any answer other than its own refusal (`bao token lookup` exiting 2 with
  "permission denied")

### Requirement: Credentials stay private

Generated values MUST reach Kubernetes and Helm only through standard input or files readable only
by the current user, and MUST NOT appear in process arguments, logs, rendered output or recipe
output. Only `just show-openchoreo-credentials` and `just show-mcp-token` SHALL print a credential.

#### Scenario: Values never in arguments or output

- **WHEN** the credentials tool runs against a stubbed kubectl that records its arguments
- **THEN** no generated value appears in the recorded arguments or in the tool's output

#### Scenario: OpenBao's start banner stays out of the logs

- **GIVEN** the OpenBao dev server prints its root token and unseal key on every start
- **WHEN** `just check-openchoreo` inspects the rendered OpenBao release, and `just
  verify-openchoreo credentials` counts the `container-logs-*` records from namespace `openbao`
  that hold `Root Token` or `Unseal Key`
- **THEN** the pod template carries `fluentbit.io/exclude: "true"`, and the count is 0

#### Scenario: Show the console login

- **WHEN** `just show-openchoreo-credentials` runs
- **THEN** it prints the console URL, the user `admin@openchoreo.dev` and its generated password, and
  the ThunderID console admin `admin` and its generated password, all read from
  `openchoreo-credentials`

### Requirement: Workload secret store

ClusterSecretStore `default` SHALL be Ready and backed by OpenBao KV v2 at path `secret`, through
Kubernetes auth. The writer role SHALL be bound only to ServiceAccount
`openbao/external-secrets-openbao`, and a NetworkPolicy SHALL let only pods in namespace
`external-secrets` reach OpenBao's API port. No sample secrets SHALL be seeded, and the OpenBao
root token MUST be revoked once OpenBao is configured. Platform credentials MUST NOT be stored in
OpenBao.

#### Scenario: A workload secret round-trips

- **WHEN** `just verify-openchoreo secrets` runs
- **THEN** ClusterSecretStore `default` is Ready, a random value written to a throwaway path under
  `secret/` appears through an ExternalSecret in a temporary namespace within 60 seconds, and the
  temporary namespace and path are deleted afterwards; the check fails when either is left behind

#### Scenario: Writer role bound to one ServiceAccount

- **WHEN** the same check logs in to OpenBao's Kubernetes auth with role
  `openchoreo-secret-writer-role`
- **THEN** the login succeeds with a token of ServiceAccount `openbao/external-secrets-openbao` and
  fails with a token of ServiceAccount `openbao/default`

#### Scenario: Nothing seeded

- **WHEN** `just check-openchoreo` inspects the rendered OpenBao release
- **THEN** its `postStart` writes no secret, ends by revoking its own token, and the dev root token
  is not `root`

### Requirement: Declarative identity bootstrap

ThunderID SHALL be bootstrapped from the repository with the users `admin`, `developer`,
`platform-engineer` and `sre` at `openchoreo.dev`, each in its matching group (`admins`,
`developers`, `platform-engineers`, `sres`). Every user password and client secret MUST be an
environment placeholder that the setup job resolves from a Kubernetes Secret. Self-registration
MUST be disabled.

#### Scenario: Placeholders are all resolvable

- **WHEN** `just check` runs
- **THEN** it fails if a `{{ .VAR }}` placeholder in the ThunderID values is neither in
  `setup.secretEnv` nor one of the chart-provided variables `PUBLIC_URL`, `ADMIN_USERNAME` and
  `ADMIN_PASSWORD`, or if a `setup.secretEnv` or `setup.admin.passwordRef` Secret key is not produced
  by the credentials tool

#### Scenario: Generated password signs in

- **WHEN** `just verify-openchoreo identity` authenticates `admin@openchoreo.dev` through ThunderID's
  authentication flow
- **THEN** the generated password succeeds and `Admin@123` is rejected

#### Scenario: Self-registration off

- **WHEN** the same check reads user type `openchoreo-user` with the system application's token
- **THEN** `allowSelfRegistration` is false

### Requirement: Only the platform's OAuth applications

Besides ThunderID's own console, ThunderID SHALL hold OAuth applications only for the portal,
`occ`, interactive MCP clients, the service MCP client, the observer, the ThunderID system
application and `oss-platform-automation`. The upstream sample applications MUST NOT be created.

#### Scenario: Sample applications absent

- **WHEN** `just verify-openchoreo identity` lists ThunderID's applications with the system
  application's token
- **THEN** none has the client ID `customer-portal-client`, `mcp-e2e-subject-client`,
  `openchoreo-rca-agent`, `openchoreo-finops-agent` or `openchoreo-workload-publisher-client`

#### Scenario: Portal redirect URI

- **WHEN** the same check reads the application `openchoreo-backstage-client`
- **THEN** its only redirect URI is
  `http://openchoreo.localhost:8180/api/auth/openchoreo-auth/handler/frame`

### Requirement: Identity issuer on the public URL

ThunderID SHALL issue tokens with the issuer `http://thunder.openchoreo.localhost:8180`, and every
OpenChoreo component SHALL validate tokens against that issuer.

#### Scenario: Discovery document

- **WHEN** `http://thunder.openchoreo.localhost:8180/.well-known/openid-configuration` is fetched on
  the server or through the workstation tunnel
- **THEN** its `issuer` is exactly `http://thunder.openchoreo.localhost:8180`

### Requirement: Platform automation identity

The OAuth application `oss-platform-automation` SHALL use the client credentials grant with
`client_secret_post`, and a ClusterAuthzRoleBinding SHALL grant its `client_id` the `admin` role.
Its client secret MUST be stored only in `openchoreo-credentials` and ThunderID's bootstrap Secret,
and MUST NOT appear in any other Secret, ConfigMap or values file.

#### Scenario: Automation token works

- **WHEN** a token is requested for `oss-platform-automation` with its generated secret and used on
  `GET http://api.openchoreo.localhost:8180/api/v1/namespaces`
- **THEN** the API answers 200 and the list contains `default`

### Requirement: Control plane, portal and API

The control plane SHALL run the OpenChoreo API, controllers, cluster gateway and Backstage portal.
The portal SHALL be served at `http://openchoreo.localhost:8180` and the API at
`http://api.openchoreo.localhost:8180`. The API's health endpoint SHALL answer without a token;
every other API request MUST be rejected without a valid token.

#### Scenario: Portal answers

- **WHEN** `just verify-openchoreo portal` requests `http://openchoreo.localhost:8180/`
- **THEN** it receives HTTP 200

#### Scenario: API health without a token

- **WHEN** `just verify-openchoreo api` requests `http://api.openchoreo.localhost:8180/health`
  without a token
- **THEN** it receives HTTP 200

#### Scenario: Unauthenticated API call

- **WHEN** `GET http://api.openchoreo.localhost:8180/api/v1/namespaces` is sent without a token
- **THEN** the API answers 401

### Requirement: Control-plane audit trail

The OpenChoreo API SHALL record audit logs for state-changing operations and store them in the
observability plane, and the observer SHALL run with auditing enabled.

#### Scenario: Smoke deployment is audited

- **GIVEN** the smoke check created its Component through the API with `occ apply`, logged in as
  `oss-platform-automation`
- **WHEN** `occ auditlogs --start <the moment just before that apply> --search podinfo-smoke
  --result success` runs with the same login
- **THEN** it returns at least one record, so an earlier run's records never count

#### Scenario: Auditing configured

- **WHEN** `just check-openchoreo` inspects the rendered control-plane and observability-plane
  releases
- **THEN** it fails unless the API's audit configuration and the observer's audit setting are both
  enabled

### Requirement: Data plane registration

ClusterDataPlane `default` SHALL be registered with its agent's CA, the secret store `default`, and
an external HTTP gateway for host `openchoreoapis.localhost` on port 19080, and SHALL reference
ClusterObservabilityPlane `default`. Its cluster agent MUST be connected.

#### Scenario: Agent connected

- **WHEN** `just verify-openchoreo planes` runs
- **THEN** ClusterDataPlane `default` reports `status.agentConnection.connected` true and its
  `observabilityPlaneRef` names ClusterObservabilityPlane `default`

### Requirement: Observability plane with OpenSearch logs and traces

The observability plane core SHALL be registered as ClusterObservabilityPlane `default` with the
OpenSearch logs module, the OpenSearch tracing module and the events collector. This layer MUST NOT
install OpenChoreo's metrics module, which `add-observability` owns.

#### Scenario: Observer connected

- **WHEN** `just verify-openchoreo planes` runs
- **THEN** ClusterObservabilityPlane `default` reports its agent connected, and
  `http://observer.openchoreo.localhost:11080/health` answers 200

#### Scenario: Component logs are searchable

- **GIVEN** the smoke component has served a request
- **WHEN** the smoke check queries the observer's logs API for that component, from the moment
  just before it applied the component
- **THEN** at least one log line is returned within 120 seconds

#### Scenario: Metrics module not installed here

- **WHEN** `just check` scans `platform/openchoreo/` and `scripts/openchoreo/`
- **THEN** it fails if either references the `observability-metrics-prometheus` chart

### Requirement: No workflow plane

The platform MUST NOT install OpenChoreo's workflow plane. Components SHALL be deployed from
prebuilt images, the default ComponentTypes SHALL be applied without workflow references, and the
portal's build features SHALL be off.

#### Scenario: No workflow plane objects

- **WHEN** `just verify-openchoreo defaults` runs
- **THEN** no ClusterWorkflowPlane, WorkflowPlane or `openchoreo-workflow-plane` namespace exists,
  and no ClusterComponentType has `spec.allowedWorkflows`

#### Scenario: Portal build features off

- **WHEN** `just check-openchoreo` inspects the rendered Backstage configuration
- **THEN** it fails unless workflows are disabled

### Requirement: Default environments and pipeline

The control-plane namespace `default` SHALL carry `openchoreo.dev/control-plane=true` and hold the
Environments `development`, `staging` and `production` on ClusterDataPlane `default`, with only
`production` marked as production, and DeploymentPipeline `default` promoting development to
staging to production.

#### Scenario: Environments and promotion order

- **WHEN** `just verify-openchoreo defaults` runs
- **THEN** exactly these three Environments exist in `default`, only `production` has
  `isProduction: true`, and the pipeline's promotion paths are development → staging and
  staging → production

### Requirement: Default projects and component types

Namespace `default` SHALL hold Project `default` and Project `smoke`, each with a Ready
ProjectReleaseBinding per environment it deploys to. The install SHALL wait only for these
bindings, so that a tenant's binding never stops the platform from converging. The cluster SHALL hold ClusterProjectType
`default`, the ClusterComponentTypes `service`, `web-application`, `worker` and `scheduled-task`,
and the five upstream ClusterTraits.

#### Scenario: Types and traits present

- **WHEN** `just verify-openchoreo defaults` runs
- **THEN** ClusterProjectType `default`, the four ClusterComponentTypes and the ClusterTraits from
  the five vendored trait files exist

#### Scenario: A tenant's binding does not block the install

- **GIVEN** a ProjectReleaseBinding in `default` that `platform/openchoreo/defaults/projects.yaml`
  does not name and that never becomes Ready
- **WHEN** the `data-plane` phase runs
- **THEN** it waits for the bindings `projects.yaml` names, by name, and not for every binding in
  the namespace

#### Scenario: Projects ready

- **WHEN** `just verify-openchoreo defaults` runs after the data plane is registered
- **THEN** Project `default` has Ready bindings for `development`, `staging` and `production`, and
  Project `smoke` has a Ready binding for `development`

### Requirement: Same URLs on the workstation and in the cluster

The console, API and ThunderID SHALL use port 8180, the observer port 11080 and applications port
19080, with the same host names and ports on the workstation, on the server and inside the cluster,
for every issuer, redirect URI, public URL and resource identifier. Server-to-server calls that
upstream sends to in-cluster Services MAY keep those Service URLs and ports. URLs on the gateway
host names and on loopback hosts MUST NOT use port 8080.

#### Scenario: Rendered URLs

- **WHEN** `just check-openchoreo` inspects the rendered releases, and the values files and
  manifests under `platform/openchoreo/` apart from the vendored upstream files
- **THEN** it fails on any `openchoreo.localhost` or `openchoreoapis.localhost` URL that does not use
  its gateway's port (8180, 11080 or 19080), and on any `localhost` or `127.0.0.1` URL other than the
  three client callbacks of `occ` and the interactive MCP clients, OpenBao's in-pod API address
  `http://127.0.0.1:8200` and the exact workstation Teams link `http://127.0.0.1:8765/` in the
  portal configuration
- **AND** it passes an in-cluster Service URL such as
  `http://openchoreo-api.openchoreo-control-plane.svc.cluster.local:8080`

#### Scenario: The API validates against the public issuer

- **WHEN** `just check-openchoreo` reads the rendered API configuration, and `just verify-openchoreo
  api` then calls the API with an automation token
- **THEN** the configured JWKS URL is `http://thunder.openchoreo.localhost:8180/oauth2/jwks` and the
  API accepts the token

### Requirement: Workstation access through tunnels

`just open-portal` SHALL run on the workstation and forward ports 8180, 11080 and 19080 through the
foundation's tunnel recipe to the same ports on the server's `127.0.0.1`; busy and reserved ports
are handled by that recipe. `just verify-portal-access` SHALL prove from the workstation that the
portal, its sign-in redirect and the observer work through the tunnel.

#### Scenario: Three forwards

- **WHEN** the forwards for `open-portal` are printed with the tunnel script's `--print` option
- **THEN** there is exactly one `-L` forward each for 8180, 11080 and 19080, all on `127.0.0.1` at
  both ends

#### Scenario: Portal sign-in redirect through the tunnel

- **WHEN** `just verify-portal-access` runs on the workstation
- **THEN** the portal answers 200, its sign-in start answers with a redirect to
  `http://thunder.openchoreo.localhost:8180/oauth2/authorize` whose `redirect_uri` is exactly
  `http://openchoreo.localhost:8180/api/auth/openchoreo-auth/handler/frame`, the discovery issuer is
  exact, the observer's health answers 200, and the tunnel is closed afterwards

### Requirement: occ access

`just login-occ` SHALL install the pinned `occ` on the workstation if it is missing, point it at
`http://api.openchoreo.localhost:8180` and start the PKCE login. Server-side automation SHALL log in
with client credentials in a temporary home directory.

#### Scenario: Server-side login

- **WHEN** `just verify-openchoreo occ` logs in with `occ login --client-credentials` as
  `oss-platform-automation` in a temporary home directory
- **THEN** `occ project list --namespace default` lists `default` and `smoke`, and the temporary
  directory is removed afterwards

#### Scenario: Workstation without occ or tunnel

- **WHEN** `just login-occ` runs with stubbed installer and curl, and the API health check fails
- **THEN** the installer was called for `occ` alone, the recipe exits non-zero with a hint to run
  `just open-portal`, and `occ login` was not started

### Requirement: MCP access

The control-plane MCP server SHALL be reachable at `http://api.openchoreo.localhost:8180/mcp` and
the observability MCP server at `http://observer.openchoreo.localhost:11080/mcp`, both protected by
ThunderID tokens. `just show-mcp-token` SHALL print an access token for the service MCP client that
is valid for at most 3600 seconds; the documentation MUST say that this token carries the `admin`
role.

#### Scenario: Tools listed with a token

- **WHEN** `just verify-openchoreo mcp` initialises an MCP session on each server with a service MCP
  client token and calls `tools/list`
- **THEN** each server returns at least one tool

#### Scenario: Token lifetime

- **WHEN** the same check decodes the service MCP client token
- **THEN** its `exp` minus `iat` is at most 3600 seconds

#### Scenario: No token

- **WHEN** an MCP request reaches either server without a token
- **THEN** the server answers 401

### Requirement: Namespace and label contract

`platform/openchoreo/namespaces.yaml` SHALL list this layer's system namespaces, the pods in them
that another layer owns, the label that marks control-plane namespaces, how environment namespaces
are named and labelled, and the label of throwaway verification namespaces. Only namespaces whose
name matches the environment namespace pattern, and verification namespaces labelled
`oss-platform.dev/verify`, SHALL carry the label `openchoreo.dev/environment`.

#### Scenario: Environment namespace matches the contract

- **WHEN** the smoke check deploys its component to `development`
- **THEN** the Deployment's namespace matches `^dp-default-smoke-development-[0-9a-f]{8}$` and
  carries `openchoreo.dev/environment=development`, `openchoreo.dev/project=smoke` and
  `openchoreo.dev/namespace=default`

#### Scenario: System namespaces carry no environment label

- **WHEN** `just verify-openchoreo namespaces` runs
- **THEN** every system namespace in the contract exists, none of them carries
  `openchoreo.dev/environment`, and no other namespace carries it unless its name matches the
  environment namespace pattern or it is labelled `oss-platform.dev/verify`

#### Scenario: Stray label found

- **GIVEN** a namespace `stray-test` labelled `openchoreo.dev/environment=production` and not
  labelled `oss-platform.dev/verify`
- **WHEN** `just verify-openchoreo namespaces` runs
- **THEN** the check prints FAIL naming `stray-test`

### Requirement: Smoke deployment to development

The smoke check SHALL deploy a public image through OpenChoreo to `development` as Component
`podinfo-smoke` in Project `smoke`, call it through the data-plane gateway, and remove it afterwards.

#### Scenario: Image served through the gateway

- **WHEN** `just verify-openchoreo smoke` runs
- **THEN** the component's Deployment becomes available within 180 seconds, and a request to its
  route on `development-default.openchoreoapis.localhost:19080` returns HTTP 200 with podinfo version
  `6.17.0`

#### Scenario: Clean-up

- **WHEN** the smoke check passes, fails or is interrupted
- **THEN** Component `podinfo-smoke` and its Workload are deleted and its Deployment is gone within
  120 seconds, and the check fails when they are not

### Requirement: Layer health verification

`just verify-openchoreo [checks...]` SHALL run the named checks, or all of them, print one PASS or
FAIL line per check, and exit non-zero when any check fails.

#### Scenario: Healthy layer

- **WHEN** `just verify-openchoreo` runs on a freshly installed cluster
- **THEN** it prints PASS for `releases`, `pods`, `planes`, `defaults`, `credentials`, `secrets`,
  `identity`, `portal`, `api`, `occ`, `mcp`, `namespaces`, `smoke` and `footprint`, and exits 0

#### Scenario: One check fails

- **GIVEN** the observability plane's cluster agent is scaled to zero and ClusterObservabilityPlane
  `default` reports `status.agentConnection.connected` false
- **WHEN** `just verify-openchoreo` runs
- **THEN** `planes` prints FAIL naming ClusterObservabilityPlane `default`, the other checks still
  run, and the recipe exits non-zero

### Requirement: Memory budget

The working memory of this layer's pods SHALL stay within 6 GiB on the single-node cluster. This
layer's pods are those in the `systemNamespaces` of `namespaces.yaml`, minus the `excludedPods` that
`add-observability` owns and budgets.

#### Scenario: Budget check

- **WHEN** `just verify-openchoreo footprint` sums the working set of this layer's pods
- **THEN** it prints the total and the five largest pods, skips every pod matching `excludedPods`,
  and fails if the total exceeds 6144 MiB

### Requirement: Layer documentation

`docs/platform-core.md` SHALL describe workstation access and the same-URL rule, the console and
ThunderID console logins, `occ` on the workstation and the server, both MCP servers with an
interactive and a header-token client set-up, the namespace and label contract, the
ProjectReleaseBinding rule, and the identity and OpenSearch reset runbooks, which name recipes
rather than hand-run commands.

#### Scenario: Sections present

- **WHEN** `just check` runs
- **THEN** it fails if `docs/platform-core.md` lacks a section on access, logins, occ, MCP, the
  namespace contract or the runbooks, or names a `just` recipe that does not exist

### Requirement: Teams link in the portal

The pinned portal SHALL offer a Teams link to the workstation view through supported
configuration. The link SHALL convey no authority or credentials. The view SHALL link back
to the portal and use the same Teams API as `osp` for a refreshing table, a creation form
and deletion with a preview and typed confirmation for the displayed team and namespace.

#### Scenario: Follow the Teams link

- **WHEN** a signed-in operator follows Teams with the companion running
- **THEN** the view offers pairing, shows the team phases after pairing and links back to OpenChoreo

#### Scenario: Delete from a stale view

- **WHEN** an operator confirms the name after the displayed revision has changed
- **THEN** the request fails with a refresh instruction and the replacement remains untouched

### Requirement: Portal organisation file

The control plane SHALL seed ConfigMap `portal-team-groups` in `openchoreo-control-plane`
with an `org.yaml` containing the stock `openchoreo-users` Group and mount it read-only at
`/app/catalog-entities` as a directory. It SHALL preserve the stock catalogue locations,
templates and any team Groups already published.

#### Scenario: Install before team tenancy

- **WHEN** the control plane is installed without the teams controller
- **THEN** the portal can load its default owner from the mounted file and retains its templates

#### Scenario: Repeat the installation

- **WHEN** the control plane is installed again after teams have been published
- **THEN** the organisation file still contains the default owner and the published teams
